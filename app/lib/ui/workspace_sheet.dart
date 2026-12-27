import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/app_theme.dart';
import 'widgets/glass_bar.dart';

/// Workspace file explorer + live file search + code previewer + 1-tap `@path` reference insertion.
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
  final _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  String _searchQuery = '';
  List<FsEntry> _searchResults = const [];
  bool _searching = false;
  int _searchGen = 0;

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
    _searchCtrl.addListener(_onSearchChanged);
    _loadDir('.');
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.removeListener(_onSearchChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    final q = _searchCtrl.text.trim();
    if (q == _searchQuery) return;
    _searchDebounce?.cancel();
    final gen = ++_searchGen;

    if (q.isEmpty) {
      setState(() {
        _searchQuery = '';
        _searchResults = const [];
        _searching = false;
      });
      return;
    }

    setState(() {
      _searchQuery = q;
      _searching = true;
      _error = null;
    });

    _searchDebounce = Timer(const Duration(milliseconds: 220), () async {
      final client = widget.controller.client;
      if (client == null) {
        if (mounted && gen == _searchGen) setState(() => _searching = false);
        return;
      }
      try {
        final found = await client.searchFiles(_root, q, limit: 40);
        if (!mounted || gen != _searchGen) return;
        setState(() {
          _searchResults = found;
          _searching = false;
        });
      } catch (e) {
        if (!mounted || gen != _searchGen) return;
        setState(() {
          _error = '$e';
          _searching = false;
        });
      }
    });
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
    if (_searchQuery.isNotEmpty) {
      _searchCtrl.clear();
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
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final canGoBack = _previewPath != null || _searchQuery.isNotEmpty || (_rel != '.' && _rel.isNotEmpty);

    return DraggableScrollableSheet(
      initialChildSize: 0.82,
      minChildSize: 0.45,
      maxChildSize: 0.95,
      expand: false,
      builder: (_, scroll) => Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: ext.faint.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
              child: Row(
                children: [
                  if (canGoBack)
                    IconButton(
                      icon: const Icon(Icons.arrow_back_rounded, size: 20),
                      onPressed: _goUp,
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: ShapeDecoration(
                          color: scheme.primary.withValues(alpha: 0.13),
                          shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        child: Icon(Icons.folder_open_rounded, size: 18, color: scheme.primary),
                      ),
                    ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _previewPath ?? (_rel == '.' ? '워크스페이스' : _rel),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, letterSpacing: -0.2),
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
                      style: FilledButton.styleFrom(
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      ),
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
                          const SnackBar(content: Text('파일 내용 복사됨')),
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
            if (_previewPath == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                child: TextField(
                  controller: _searchCtrl,
                  style: const TextStyle(fontSize: 13.5),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '파일 빠른 검색 (예: main.dart, broker)...',
                    hintStyle: TextStyle(color: ext.faint, fontSize: 13.5),
                    prefixIcon: Icon(Icons.search_rounded, size: 18, color: ext.faint),
                    suffixIcon: _searching
                        ? Padding(
                            padding: const EdgeInsets.all(11),
                            child: SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 1.8, color: scheme.primary),
                            ),
                          )
                        : _searchQuery.isNotEmpty
                            ? IconButton(
                                icon: Icon(Icons.close_rounded, size: 16, color: ext.faint),
                                onPressed: () => _searchCtrl.clear(),
                              )
                            : null,
                    filled: true,
                    fillColor: ext.codeFill,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: ext.hairline, width: 0.8),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: scheme.primary, width: 1.2),
                    ),
                  ),
                ),
              ),
            const Divider(),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                  : _error != null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Text(_error!, style: TextStyle(color: ext.err)),
                          ),
                        )
                      : _previewPath != null
                          ? _buildPreview(ext)
                          : _searchQuery.isNotEmpty
                              ? _buildSearchResults(scroll, ext, scheme)
                              : _buildList(scroll, ext, scheme),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchResults(ScrollController scroll, MistThemeExt ext, ColorScheme scheme) {
    if (_searching && _searchResults.isEmpty) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_searchResults.isEmpty) {
      return Center(
        child: Text(
          '"$_searchQuery"에 해당하는 파일이 없습니다',
          style: TextStyle(fontSize: 13.5, color: ext.faint),
        ),
      );
    }
    return ListView(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 18),
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            '검색 결과 · ${_searchResults.length}개',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: ext.faint),
          ),
        ),
        GlassSurface(
          tier: GlassTier.card,
          borderRadius: BorderRadius.circular(18),
          child: Column(
            children: [
              for (int i = 0; i < _searchResults.length; i++) ...[
                if (i > 0) Divider(height: 1, indent: 14, endIndent: 14, color: ext.hairline.withValues(alpha: 0.6)),
                _entryRow(_searchResults[i], ext, scheme, showPathSubtitle: true),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildList(ScrollController scroll, MistThemeExt ext, ColorScheme scheme) {
    if (_entries.isEmpty) {
      return Center(child: Text('비어 있는 폴더입니다', style: TextStyle(color: ext.faint)));
    }
    return ListView(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 18),
      children: [
        GlassSurface(
          tier: GlassTier.card,
          borderRadius: BorderRadius.circular(18),
          child: Column(
            children: [
              for (int i = 0; i < _entries.length; i++) ...[
                if (i > 0) Divider(height: 1, indent: 14, endIndent: 14, color: ext.hairline.withValues(alpha: 0.6)),
                _entryRow(_entries[i], ext, scheme),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _entryRow(FsEntry e, MistThemeExt ext, ColorScheme scheme, {bool showPathSubtitle = false}) {
    return ListTile(
      dense: true,
      leading: Container(
        width: 30,
        height: 30,
        decoration: ShapeDecoration(
          color: (e.isDir ? scheme.primary : ext.muted).withValues(alpha: 0.11),
          shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(9)),
        ),
        child: Icon(
          e.isDir ? Icons.folder_rounded : Icons.description_outlined,
          size: 17,
          color: e.isDir ? scheme.primary : ext.muted,
        ),
      ),
      title: Text(
        e.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 13.5, fontWeight: e.isDir ? FontWeight.w600 : FontWeight.w500),
      ),
      subtitle: showPathSubtitle
          ? Text(
              e.path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontFamily: 'monospace', fontSize: 11, color: ext.faint),
            )
          : null,
      trailing: e.isDir
          ? Icon(Icons.chevron_right_rounded, size: 18, color: ext.faint)
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (e.size > 0) Text(_formatBytes(e.size), style: TextStyle(fontSize: 11, color: ext.faint)),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.alternate_email_rounded, size: 16, color: scheme.primary),
                  tooltip: '채팅에 @참조 넣기',
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    Navigator.pop(context);
                    widget.onInsertReference(e.path);
                  },
                ),
              ],
            ),
      onTap: () => e.isDir ? _loadDir(e.path) : _openFile(e.path),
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
            decoration: ShapeDecoration(
              color: ext.codeFill,
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: ext.hairline, width: 0.7),
              ),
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
