import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

void main() {
  group('WorkspacePathCompactor.normalizePath', () {
    test('strips leading Windows drive slash, file URI, and normalizes separators', () {
      expect(
        WorkspacePathCompactor.normalizePath(
          r'/C:/Users/alice/code/acme/app\lib\main.dart',
        ),
        equals('C:/Users/alice/code/acme/app/lib/main.dart'),
      );
      expect(
        WorkspacePathCompactor.normalizePath(
          'file:///C:/Users/alice/code/acme/README.md',
        ),
        equals('C:/Users/alice/code/acme/README.md'),
      );
      expect(
        WorkspacePathCompactor.normalizePath(
          'file:///home/alice/my%20repo/src/lib.rs',
        ),
        equals('/home/alice/my repo/src/lib.rs'),
      );
      expect(
        WorkspacePathCompactor.normalizePath('/home/alice/acme//src///mod.rs/'),
        equals('/home/alice/acme/src/mod.rs'),
      );
      expect(
        WorkspacePathCompactor.normalizePath('//files.internal.example/share/a'),
        equals('//files.internal.example/share/a'),
      );
      expect(WorkspacePathCompactor.normalizePath('/'), equals('/'));
      expect(WorkspacePathCompactor.normalizePath('C:/'), equals('C:/'));
    });

    test('handles malformed percent-encoding gracefully without throwing', () {
      expect(
        WorkspacePathCompactor.normalizePath('file:///home/alice/100%ZZ/a.txt'),
        equals('/home/alice/100%ZZ/a.txt'),
      );
    });
  });

  group('WorkspacePathCompactor.compactFilePath', () {
    final catalog = WorkspacePathCatalog(
      homeDirectory: r'C:\Users\alice',
      roots: const <WorkspacePathRoot>[
        WorkspacePathRoot(
          path: r'C:\Users\alice\code\acme-app',
          projectId: 'proj-acme',
          projectName: 'acme-app',
          workspaceLabel: 'main',
          isMainCheckout: true,
        ),
        WorkspacePathRoot(
          path: r'C:\Users\alice\code\acme-app-wt-turns',
          projectId: 'proj-acme',
          projectName: 'acme-app',
          workspaceLabel: 'feat/host-turns',
          isMainCheckout: false,
        ),
        WorkspacePathRoot(
          path: r'C:\Users\alice\code\acme-core',
          projectId: 'proj-core',
          projectName: 'acme-core',
          workspaceLabel: 'main',
          isMainCheckout: true,
        ),
        WorkspacePathRoot(
          path: r'C:\Users\alice\code\acme-core-wt-sync',
          projectId: 'proj-core',
          projectName: 'acme-core',
          workspaceLabel: 'sync-v2',
          isMainCheckout: false,
        ),
      ],
    );

    const sessionWs = r'C:\Users\alice\code\acme-app';

    test('omits root prefix for files inside active session workspace', () {
      final result = WorkspacePathCompactor.compactFilePath(
        '/C:/Users/alice/code/acme-app/app/lib/services/README.md',
        sessionWorkspacePath: sessionWs,
        catalog: catalog,
      );
      expect(result.scopeLabel, isNull);
      expect(result.displayText, equals('app/lib/services/README.md'));
      expect(
        result.fullText,
        equals('C:/Users/alice/code/acme-app/app/lib/services/README.md'),
      );
      expect(result.isPath, isTrue);
      expect(result.isCompacted, isTrue);
    });

    test('uses concise worktree label when crossing into sibling worktree of same project', () {
      final result = WorkspacePathCompactor.compactFilePath(
        'c:/users/alice/code/acme-app-wt-turns/crates/core/src/state.rs',
        sessionWorkspacePath: sessionWs,
        catalog: catalog,
      );
      expect(result.scopeLabel, equals('feat/host-turns'));
      expect(result.isWorktreeScope, isTrue);
      expect(result.displayText, equals('crates/core/src/state.rs'));
      expect(
        result.plainSummary,
        equals('[feat/host-turns] crates/core/src/state.rs'),
      );
    });

    test('uses project name for another registered project main checkout and project · branch for its worktree', () {
      final otherMain = WorkspacePathCompactor.compactFilePath(
        r'C:\Users\alice\code\acme-core\Cargo.toml',
        sessionWorkspacePath: sessionWs,
        catalog: catalog,
      );
      expect(otherMain.scopeLabel, equals('acme-core'));
      expect(otherMain.isWorktreeScope, isFalse);
      expect(otherMain.displayText, equals('Cargo.toml'));

      final otherWorktree = WorkspacePathCompactor.compactFilePath(
        r'C:\Users\alice\code\acme-core-wt-sync\src\engine\turn.rs',
        sessionWorkspacePath: sessionWs,
        catalog: catalog,
      );
      expect(otherWorktree.scopeLabel, equals('acme-core · sync-v2'));
      expect(otherWorktree.isWorktreeScope, isTrue);
      expect(otherWorktree.displayText, equals('src/engine/turn.rs'));
    });

    test('prefers deepest matching nested root via longest-prefix match', () {
      final nestedCatalog = WorkspacePathCatalog(
        roots: const <WorkspacePathRoot>[
          WorkspacePathRoot(
            path: '/workspace/monorepo',
            projectId: 'p1',
            projectName: 'monorepo',
            workspaceLabel: 'main',
            isMainCheckout: true,
          ),
          WorkspacePathRoot(
            path: '/workspace/monorepo/.worktrees/feature-x',
            projectId: 'p1',
            projectName: 'monorepo',
            workspaceLabel: 'feature-x',
            isMainCheckout: false,
          ),
        ],
      );
      final hit = WorkspacePathCompactor.compactFilePath(
        '/workspace/monorepo/.worktrees/feature-x/lib/app.dart',
        sessionWorkspacePath: '/workspace/monorepo',
        catalog: nestedCatalog,
      );
      expect(hit.scopeLabel, equals('feature-x'));
      expect(hit.displayText, equals('lib/app.dart'));
    });

    test('does not falsely match unregistered sibling directory sharing a string prefix', () {
      final sibling = WorkspacePathCompactor.compactFilePath(
        r'C:\Users\alice\code\acme-app-unregistered\lib\main.dart',
        sessionWorkspacePath: sessionWs,
        catalog: catalog,
      );
      expect(sibling.scopeLabel, isNull);
      expect(sibling.displayText, equals('~/code/acme-app-unregistered/lib/main.dart'));
    });

    test('compresses home directory to ~/ and shortens RFC 4122 UUID path segments', () {
      final hit = WorkspacePathCompactor.compactFilePath(
        '/C:/Users/alice/.config/tool/brain/abd9b1df-0ad2-439f-9cd4-634411d39638/notes.md',
        sessionWorkspacePath: sessionWs,
        catalog: catalog,
      );
      expect(hit.scopeLabel, isNull);
      expect(
        hit.displayText,
        equals('~/.config/tool/brain/abd9…9638/notes.md'),
      );
      expect(
        hit.fullText,
        equals(
          'C:/Users/alice/.config/tool/brain/abd9b1df-0ad2-439f-9cd4-634411d39638/notes.md',
        ),
      );
    });
  });

  group('WorkspacePathCompactor.extractFileTitlePath', () {
    test('extracts paths from agent File/Read titles and preserves line suffixes', () {
      final agyRead = WorkspacePathCompactor.extractFileTitlePath(
        'File /C:/Users/alice/code/acme-app/README.md',
      );
      expect(agyRead?.path, equals('/C:/Users/alice/code/acme-app/README.md'));
      expect(agyRead?.lineSuffix, isNull);

      final withLine = WorkspacePathCompactor.extractFileTitlePath(
        'Read /workspace/app/lib/main.dart:42-88',
      );
      expect(withLine?.path, equals('/workspace/app/lib/main.dart'));
      expect(withLine?.lineSuffix, equals('42-88'));

      final nonPath = WorkspacePathCompactor.extractFileTitlePath(
        'MCP Tool UpdateIssue',
      );
      expect(nonPath, isNull);
    });
  });

  group('WorkspacePathCompactor.compactShellCommand', () {
    final catalog = WorkspacePathCatalog(
      homeDirectory: r'C:\Users\alice',
      roots: const <WorkspacePathRoot>[
        WorkspacePathRoot(
          path: r'C:\Users\alice\code\acme-app',
          projectId: 'proj-acme',
          projectName: 'acme-app',
          workspaceLabel: 'main',
          isMainCheckout: true,
        ),
        WorkspacePathRoot(
          path: r'C:\Users\alice\code\acme-core-wt-turns',
          projectId: 'proj-core',
          projectName: 'acme-core',
          workspaceLabel: 'host-turns',
          isMainCheckout: false,
        ),
      ],
    );

    const sessionWs = r'C:\Users\alice\code\acme-app';

    test('strips PowerShell Set-Location prefix into worktree scope badge', () {
      final result = WorkspacePathCompactor.compactShellCommand(
        r'Set-Location "C:\Users\alice\code\acme-core-wt-turns"; cargo check --workspace',
        sessionWorkspacePath: sessionWs,
        catalog: catalog,
      );
      expect(result, isNotNull);
      expect(result!.scopeLabel, equals('acme-core · host-turns'));
      expect(result.isWorktreeScope, isTrue);
      expect(result.displayText, equals('cargo check --workspace'));
      expect(result.isPath, isFalse);
      expect(
        result.fullText,
        equals(
          r'Set-Location "C:\Users\alice\code\acme-core-wt-turns"; cargo check --workspace',
        ),
      );
    });

    test('silently drops redundant cd/Set-Location targeting active session workspace', () {
      final result = WorkspacePathCompactor.compactShellCommand(
        r'Set-Location "C:\Users\alice\code\acme-app"; flutter test',
        sessionWorkspacePath: sessionWs,
        catalog: catalog,
      );
      expect(result, isNotNull);
      expect(result!.scopeLabel, isNull);
      expect(result.displayText, equals('flutter test'));
    });

    test('handles POSIX cd && command and leaves standalone cd untouched', () {
      final posix = WorkspacePathCompactor.compactShellCommand(
        "cd '/Users/alice/other/scripts' && ./run.sh",
        sessionWorkspacePath: '/Users/alice/code/acme-app',
      );
      expect(posix, isNotNull);
      expect(posix!.scopeLabel, equals('scripts'));
      expect(posix.displayText, equals('./run.sh'));

      final standalone = WorkspacePathCompactor.compactShellCommand(
        r'Set-Location "C:\Users\alice\code\acme-app"',
        sessionWorkspacePath: sessionWs,
        catalog: catalog,
      );
      expect(standalone, isNull);
    });

    test('resolves nested worktree in Set-Location and preserves first main branch label on dedupe', () {
      final nestedCatalog = WorkspacePathCatalog(
        roots: const <WorkspacePathRoot>[
          WorkspacePathRoot(
            path: '/workspace/monorepo',
            projectId: 'p1',
            projectName: 'monorepo',
            workspaceLabel: 'feat/main-branch',
            isMainCheckout: true,
          ),
          // Duplicate fallback main entry must not clobber cached branch label.
          WorkspacePathRoot(
            path: '/workspace/monorepo/',
            projectId: 'p1',
            projectName: 'monorepo',
            workspaceLabel: 'monorepo',
            isMainCheckout: true,
          ),
          WorkspacePathRoot(
            path: '/workspace/monorepo/.worktrees/wt-1',
            projectId: 'p1',
            projectName: 'monorepo',
            workspaceLabel: 'wt-1',
            isMainCheckout: false,
          ),
        ],
      );

      final nestedCmd = WorkspacePathCompactor.compactShellCommand(
        'cd "/workspace/monorepo/.worktrees/wt-1" && dart test',
        sessionWorkspacePath: '/workspace/monorepo',
        catalog: nestedCatalog,
      );
      expect(nestedCmd, isNotNull);
      expect(nestedCmd!.scopeLabel, equals('wt-1'));
      expect(nestedCmd.isWorktreeScope, isTrue);

      final backToMain = WorkspacePathCompactor.compactFilePath(
        '/workspace/monorepo/README.md',
        sessionWorkspacePath: '/workspace/monorepo/.worktrees/wt-1',
        catalog: nestedCatalog,
      );
      expect(nestedCatalog.roots.length, equals(2));
      expect(backToMain.scopeLabel, equals('feat/main-branch'));
      expect(backToMain.displayText, equals('README.md'));
    });
  });
}
