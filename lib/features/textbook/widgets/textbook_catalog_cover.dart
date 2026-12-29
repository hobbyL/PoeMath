import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/data/models/textbook_catalog.dart';
import 'package:poemath/features/textbook/providers/textbook_providers.dart';
import 'package:poemath/features/textbook/widgets/textbook_pdf_cover.dart';

/// Loads a verified remote catalog cover from disk first, then the network.
class TextbookCatalogCover extends ConsumerStatefulWidget {
  const TextbookCatalogCover({
    super.key,
    required this.entry,
    required this.fit,
    required this.unavailableStatus,
  });

  final TextbookCatalogEntry entry;
  final BoxFit fit;
  final String unavailableStatus;

  @override
  ConsumerState<TextbookCatalogCover> createState() =>
      _TextbookCatalogCoverState();
}

class _TextbookCatalogCoverState extends ConsumerState<TextbookCatalogCover> {
  File? _file;
  bool _loading = true;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(TextbookCatalogCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.book.pdfSha256 != widget.entry.book.pdfSha256 ||
        oldWidget.entry.coverUrl != widget.entry.coverUrl ||
        oldWidget.entry.coverSha256 != widget.entry.coverSha256) {
      setState(() {
        _file = null;
        _loading = true;
      });
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final generation = ++_generation;
    try {
      final file = await ref
          .read(textbookRemoteCoverCacheProvider)
          .getOrFetch(widget.entry);
      if (!mounted || generation != _generation) return;
      setState(() {
        _file = file;
        _loading = false;
      });
    } on Object {
      if (!mounted || generation != _generation) return;
      setState(() {
        _file = null;
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final file = _file;
    if (file != null) {
      return Image.file(
        file,
        fit: widget.fit,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => TextbookCoverPlaceholder(
          title: widget.entry.book.title,
          status: widget.unavailableStatus,
        ),
      );
    }
    return TextbookCoverPlaceholder(
      title: widget.entry.book.title,
      status: _loading ? '正在加载封面' : widget.unavailableStatus,
    );
  }
}
