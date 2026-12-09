vim9script

var lspOpts = {
    hoverInPreview: v:false,
    outlineWinSize: 30,
    showDiagWithVirtualText: v:false,
    diagVirtualTextAlign: 'after',
    diagVirtualTextWrap: 'truncate'
}
autocmd User LspSetup call LspOptionsSet(lspOpts)

var lspServers = [
    {
      name: 'golang',
      filetype: ['go', 'gomod'],
      path: 'gopls',
      args: ['serve'],
      syncInit: v:true
    },
    {
      name: 'pyright',
      filetype: 'python',
      path: 'pyright-langserver',
      args: ['--stdio'],
       workspaceConfig: {
        python: {
         analysis: {
          typeCheckingMode: 'standart',
          diagnosticsMode: 'openFilesOnly',
           diagnosticSeverityOverrides: {
            strictParameterNoneValue: 'false',
            reportMissingImports: 'error',
            reportUndefinedVariable: 'error',
            reportAssertAlwaysTrue: 'information',
            reportWildcardImportFromLibrary: 'warning',
            reportGeneralTypeIssues: 'none',
            reportOptionalSubscript: 'none',
            reportOptionalMemberAccess: 'none',
            reportOptionalCall: 'none',
            reportOptionalIterable: 'none',
            reportOptionalContextManager: 'none',
            reportOptionalOperand: 'none',
            reportTypedDictNotRequiredAccess: 'information',
            reportPrivateImportUsage: 'error',
            reportUnboundVariable: 'error',
            reportUnusedCoroutine: 'information',
            reportConstantRedefinition: 'warning',
            reportDeprecated: 'information',
            reportDuplicateImport: 'warning',
            reportPrivateUsage: 'error',
            reportUnnecessaryCast: 'information',
            reportUnnecessaryComparison: 'information',
            reportUnnecessaryContains: 'information',
            reportUnnecessaryIsInstance: 'information',
            reportUnusedImport: 'information',
            reportUnusedVariable: 'information',
          }
         }
        }
       }
    },
    {
      name: 'ruff',
      filetype: 'python',
      path: 'ruff',
      args: ['server', '--preview'],
      features: {
          codeAction: true,
          documentFormatting: true
      },
    },
    {
      name: 'sqls',
      filetype: 'sql',
      path: 'sqls',
      args: ["-config", "$HOME/.config/sqls/config.yml"],
      syncInit: v:true,
    },
]

autocmd User LspSetup call LspAddServer(lspServers)

# highlight LspErrorText       guibg=#343f44 guifg=#e67e80
# highlight LspWarningText     guibg=#343f44 guifg=#dbbc7f
# highlight LspInformationText guibg=#343f44 guifg=#d699b6
