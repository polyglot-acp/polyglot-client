import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'glow_layer.dart';
import 'polyglot_icons.dart';
import 'polyglot_theme.dart';

/// Descriptor for a pluggable file-icon pack (MIT-licensed SVGs or minimal).
final class FileIconPackDescriptor {
  const FileIconPackDescriptor({
    required this.id,
    required this.name,
    required this.description,
  });

  final String id;
  final String name;
  final String description;

  static const List<FileIconPackDescriptor> all = [
    FileIconPackDescriptor(
      id: 'catppuccin',
      name: 'Catppuccin',
      description: 'MIT Catppuccin Icons (Mocha dark / Latte light)',
    ),
    FileIconPackDescriptor(
      id: 'minimal',
      name: 'Minimal',
      description: 'Quiet monochrome document glyphs',
    ),
  ];
}

/// Maps file paths and filenames to bundled MIT-licensed Catppuccin SVG icons
/// (Mocha for Dark "Deep Field", Latte for Light "Flight Manual").
abstract final class CatppuccinFileIconResolver {
  /// Package hosting the bundled Catppuccin SVG assets.
  static const String assetPackage = 'polyglot_ui_kit';

  static const Map<String, String> _exactFileNames = <String, String>{
    'pubspec.yaml': 'dart',
    'pubspec.lock': 'lock',
    'package.json': 'npm',
    'package-lock.json': 'lock',
    'yarn.lock': 'lock',
    'pnpm-lock.yaml': 'lock',
    'cargo.toml': 'cargo',
    'cargo.lock': 'lock',
    'dockerfile': 'docker',
    'docker-compose.yml': 'docker',
    'docker-compose.yaml': 'docker',
    'compose.yml': 'docker',
    'compose.yaml': 'docker',
    'makefile': 'makefile',
    'cmakelists.txt': 'cmake',
    'license': 'license',
    'license.md': 'license',
    'license.txt': 'license',
    'readme': 'readme',
    'readme.md': 'readme',
    '.gitignore': 'git',
    '.gitattributes': 'git',
    '.gitmodules': 'git',
    '.env': 'env',
    '.env.local': 'env',
    '.env.example': 'env',
    'build.gradle': 'gradle',
    'build.gradle.kts': 'gradle',
    'settings.gradle': 'gradle',
    'settings.gradle.kts': 'gradle',
  };

  static const Map<String, String> _extensions = <String, String>{
    '.dart': 'dart',
    '.ts': 'typescript',
    '.mts': 'typescript',
    '.cts': 'typescript',
    '.tsx': 'typescript-react',
    '.js': 'javascript',
    '.mjs': 'javascript',
    '.cjs': 'javascript',
    '.jsx': 'javascript-react',
    '.py': 'python',
    '.pyi': 'python',
    '.rs': 'rust',
    '.go': 'go',
    '.java': 'java',
    '.kt': 'kotlin',
    '.kts': 'kotlin',
    '.swift': 'swift',
    '.c': 'c',
    '.h': 'c',
    '.cc': 'cpp',
    '.cpp': 'cpp',
    '.cxx': 'cpp',
    '.hpp': 'cpp',
    '.hh': 'cpp',
    '.cs': 'csharp',
    '.rb': 'ruby',
    '.php': 'php',
    '.lua': 'lua',
    '.zig': 'zig',
    '.json': 'json',
    '.jsonc': 'json',
    '.arb': 'json',
    '.yaml': 'yaml',
    '.yml': 'yaml',
    '.toml': 'toml',
    '.xml': 'xml',
    '.plist': 'xml',
    '.xaml': 'xml',
    '.csv': 'csv',
    '.tsv': 'csv',
    '.md': 'markdown',
    '.mdx': 'markdown',
    '.markdown': 'markdown',
    '.html': 'html',
    '.htm': 'html',
    '.css': 'css',
    '.scss': 'sass',
    '.sass': 'sass',
    '.svg': 'svg',
    '.png': 'image',
    '.jpg': 'image',
    '.jpeg': 'image',
    '.webp': 'image',
    '.gif': 'image',
    '.ico': 'image',
    '.sh': 'bash',
    '.bash': 'bash',
    '.zsh': 'bash',
    '.ps1': 'powershell',
    '.psm1': 'powershell',
    '.bat': 'bash',
    '.cmd': 'bash',
    '.sql': 'database',
    '.sqlite': 'database',
    '.db': 'database',
    '.graphql': 'graphql',
    '.gql': 'graphql',
    '.proto': 'proto',
    '.lock': 'lock',
    '.env': 'env',
    '.diff': 'diff',
    '.patch': 'diff',
    '.log': 'log',
    '.txt': 'text',
    '.pdf': 'pdf',
    '.zip': 'zip',
    '.tar': 'zip',
    '.gz': 'zip',
    '.wasm': 'wasm',
    '.cmake': 'cmake',
    '.gradle': 'gradle',
  };

  /// Resolves a bundled Catppuccin icon stem (e.g. `'dart'`, `'python'`, `'default_file'`).
  static String resolveIconName(String filePath) {
    final normalized = filePath.replaceAll('\\', '/');
    final base = p.posix.basename(normalized).toLowerCase();
    final exact = _exactFileNames[base];
    if (exact != null) return exact;
    if (base.startsWith('.env.')) return 'env';
    if (base.startsWith('dockerfile.')) return 'docker';

    final ext = p.posix.extension(base);
    return _extensions[ext] ?? 'default_file';
  }

  /// Asset path for [filePath] matching [isDark] (`mocha` vs `latte`).
  static String assetPathFor(String filePath, {required bool isDark}) {
    final flavor = isDark ? 'mocha' : 'latte';
    final iconName = resolveIconName(filePath);
    return 'assets/icons/catppuccin/$flavor/$iconName.svg';
  }

  /// Asset path for the bundled Catppuccin folder icon matching [isDark].
  static String folderAssetPath({required bool isDark}) {
    final flavor = isDark ? 'mocha' : 'latte';
    return 'assets/icons/catppuccin/$flavor/folder.svg';
  }
}

/// Displays the bundled MIT Catppuccin folder SVG icon (`mocha` / `latte`)
/// or a minimal outline glyph when `minimal` pack is selected.
final class PolyglotFolderIcon extends StatelessWidget {
  const PolyglotFolderIcon({
    super.key,
    this.size = 15,
    this.themeIdOverride,
  });

  final double size;
  final String? themeIdOverride;

  @override
  Widget build(BuildContext context) {
    final themeId =
        themeIdOverride ?? PolyglotWindowScope.fileIconThemeIdOf(context);
    final colors = context.colors;

    if (themeId == 'minimal') {
      return Icon(PolyglotIcons.folder, size: size, color: colors.textMuted);
    }

    final assetPath = CatppuccinFileIconResolver.folderAssetPath(
      isDark: context.isDark,
    );
    return SizedBox(
      width: size,
      height: size,
      child: SvgPicture.asset(
        assetPath,
        package: CatppuccinFileIconResolver.assetPackage,
        width: size,
        height: size,
        fit: BoxFit.contain,
        placeholderBuilder: (_) =>
            Icon(PolyglotIcons.folder, size: size, color: colors.textMuted),
      ),
    );
  }
}

/// Displays the active file-icon pack glyph for [filePath].
///
/// Uses bundled MIT-licensed Catppuccin SVGs (`mocha` / `latte`) by default
/// and degrades gracefully to a quiet monochrome glyph when `minimal` is chosen
/// or if an asset is unavailable.
final class PolyglotFileIcon extends StatelessWidget {
  const PolyglotFileIcon({
    super.key,
    required this.filePath,
    this.size = 15,
    this.themeIdOverride,
  });

  final String filePath;
  final double size;
  final String? themeIdOverride;

  @override
  Widget build(BuildContext context) {
    final themeId =
        themeIdOverride ?? PolyglotWindowScope.fileIconThemeIdOf(context);
    final colors = context.colors;

    if (themeId == 'minimal') {
      return Icon(PolyglotIcons.changes, size: size, color: colors.textMuted);
    }

    final assetPath = CatppuccinFileIconResolver.assetPathFor(
      filePath,
      isDark: context.isDark,
    );
    return SizedBox(
      width: size,
      height: size,
      child: SvgPicture.asset(
        assetPath,
        package: CatppuccinFileIconResolver.assetPackage,
        width: size,
        height: size,
        fit: BoxFit.contain,
        placeholderBuilder: (_) =>
            Icon(PolyglotIcons.changes, size: size, color: colors.textMuted),
      ),
    );
  }
}
