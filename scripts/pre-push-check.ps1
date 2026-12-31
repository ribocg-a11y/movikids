# Pacote J - gate local antes de git push (versoes FE + paridade HTTP + portal readonly)
# Uso:
#   .\scripts\pre-push-check.ps1
#   .\scripts\pre-push-check.ps1 -SkipNetworkTests
#
# Ordem I24: git commit (I3) ANTES deste script — guard.i24.pre-push exige working tree limpa
#
# Pos-push (obrigatorio apos git push FE — Regra 8 / I24):
#   .\scripts\verify-publish-complete.ps1
#   .\scripts\encerramento-sessao.ps1
#
# Hook opcional (uma vez no repo):
#   git config core.hooksPath githooks

param(
  [switch]$SkipNetworkTests,
  [switch]$ForceOperacao
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
Set-Location $root

$result = [ordered]@{
  startedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
  checks = @()
  status = "ok"
}

function Add-Check {
  param([string]$Name, [string]$Status, [string]$Detail = "")
  $script:result.checks += [ordered]@{ name = $Name; status = $Status; detail = $Detail }
  if ($Status -eq "fail") { $script:result.status = "fail" }
}

function Read-MkVersion {
  param([string]$Path, [string]$Pattern)
  if (-not (Test-Path $Path)) { return $null }
  $m = Select-String -Path $Path -Pattern $Pattern | Select-Object -First 1
  if (-not $m) { return $null }
  return $m.Matches.Groups[1].Value
}

function Test-PageDivBalance {
  param([string]$Html, [string]$PageId)
  $idNeedle = "id=`"$PageId`""
  $start = $Html.IndexOf($idNeedle)
  if ($start -lt 0) { return $null }
  $divStart = $Html.LastIndexOf("<div", $start)
  if ($divStart -lt 0) { return $null }
  $tail = $Html.Substring($divStart)
  $nextPage = [regex]::Match($tail, '<!--[^>]*PAGE:')
  $len = if ($nextPage.Success) { $nextPage.Index } else { $tail.Length }
  $chunk = $tail.Substring(0, $len)
  $opens = ([regex]::Matches($chunk, "<div[\s>]")).Count
  $closes = ([regex]::Matches($chunk, "</div>")).Count
  return [ordered]@{ page = $PageId; opens = $opens; closes = $closes; balanced = ($opens -eq $closes) }
}

Write-Host "MOVI KIDS pre-push-check (Pacote J)" -ForegroundColor Cyan

try {
  $mkVer = Read-MkVersion (Join-Path $root "mk-version.js") "MK_VERSION\s*=\s*'([^']+)'"
  $swVer = Read-MkVersion (Join-Path $root "sw.js") "SW_VERSION\s*=\s*'([^']+)'"
  if (-not $mkVer) { throw "mk-version.js sem MK_VERSION" }
  if (-not $swVer) { throw "sw.js sem SW_VERSION" }

  if ($mkVer -ne $swVer) {
    Add-Check "versao.mk-vs-sw" "fail" "mk-version=$mkVer sw=$swVer"
  } else {
    Add-Check "versao.mk-vs-sw" "ok" $mkVer
  }

  $indexPath = Join-Path $root "index.html"
  $indexRaw = Get-Content -Path $indexPath -Raw -Encoding UTF8
  $scriptTags = [regex]::Matches($indexRaw, '\?(?:v|nocache)=([0-9]+\.[0-9]+(?:\.[0-9]+)?)')
  $badTags = @($scriptTags | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -ne $mkVer })
  if ($badTags.Count -gt 0) {
    Add-Check "versao.index-cache-bust" "fail" ("desalinhado: " + ($badTags | Select-Object -Unique) -join ", ")
  } else {
    Add-Check "versao.index-cache-bust" "ok" ("?v=" + $mkVer)
  }

  $gpPath = Join-Path $root "gestao-pessoas.html"
  if (Test-Path $gpPath) {
    $gpRaw = Get-Content -Path $gpPath -Raw -Encoding UTF8
    $gpTags = [regex]::Matches($gpRaw, '\?(?:v|nocache)=([0-9]+\.[0-9]+(?:\.[0-9]+)?)')
    $gpBad = @($gpTags | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -ne $mkVer })
    if ($gpBad.Count -gt 0) {
      Add-Check "versao.gestao-pessoas-cache-bust" "fail" ("desalinhado: " + ($gpBad | Select-Object -Unique) -join ", ")
    } else {
      Add-Check "versao.gestao-pessoas-cache-bust" "ok" ("?v=" + $mkVer)
    }
  } else {
    Add-Check "versao.gestao-pessoas-cache-bust" "fail" "gestao-pessoas.html ausente"
  }

  # I193 — parse JS obrigatório ANTES de qualquer push FE (I191 quebrou prod com `*/` em comentário)
  $jsSyntaxScript = Join-Path $root "scripts\guard-js-syntax.ps1"
  if (Test-Path $jsSyntaxScript) {
    $jsOut = & $jsSyntaxScript -Quiet 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
      $jsDetail = (($jsOut.Trim() -replace '\s+', ' '))
      if ($jsDetail.Length -gt 180) { $jsDetail = $jsDetail.Substring(0, 180) }
      if ([string]::IsNullOrWhiteSpace($jsDetail)) { $jsDetail = "node --check falhou — rode scripts/guard-js-syntax.ps1" }
      Add-Check "guard.i193.js.syntax" "fail" ("I193: " + $jsDetail)
    } else {
      Add-Check "guard.i193.js.syntax" "ok" "mk-*.js + sw.js parse OK"
    }
  } else {
    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    if (-not $nodeCmd) {
      Add-Check "guard.i193.js.syntax" "fail" "node ausente — nao da para validar parse JS (I193)"
    } else {
      $jsFail = @()
      Get-ChildItem -Path $root -Filter "mk-*.js" -File | ForEach-Object {
        & node --check $_.FullName 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { $jsFail += $_.Name }
      }
      $swJs = Join-Path $root "sw.js"
      if (Test-Path $swJs) {
        & node --check $swJs 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { $jsFail += "sw.js" }
      }
      if ($jsFail.Count -gt 0) {
        Add-Check "guard.i193.js.syntax" "fail" ("SyntaxError: " + ($jsFail -join ", "))
      } else {
        Add-Check "guard.i193.js.syntax" "ok" "mk-*.js + sw.js parse OK"
      }
    }
  }

  $i24Guard = Join-Path $root "scripts\guard-i24-publicacao.ps1"
  if (Test-Path $i24Guard) {
    & $i24Guard -Mode PrePush -SkipNetwork 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
      Add-Check "guard.i24.pre-push" "fail" "arquivos I3 sujos ou bump sem commit - ver guard-i24-publicacao"
    } else {
      Add-Check "guard.i24.pre-push" "ok" "I3 limpo para push"
    }
  }

  $apiPath = Join-Path $root "mk-api.js"
  $apiRaw = if (Test-Path $apiPath) { Get-Content -Path $apiPath -Raw -Encoding UTF8 } else { "" }
  if ($indexRaw -notmatch 'mkGuardEscritaBrowser_' -and $apiRaw -notmatch 'mkGuardEscritaBrowser_') {
    Add-Check "guard.post.escritas" "fail" "mkGuardEscritaBrowser_ ausente (index.html ou mk-api.js)"
  } else {
    Add-Check "guard.post.escritas" "ok" "presente"
  }
  if ($apiRaw -match 'method:\s*[''"]POST[''"]') {
    Add-Check "static.no-post-api" "fail" "mk-api.js contem method POST"
  } elseif (Test-Path $apiPath) {
    Add-Check "static.no-post-api" "ok" "sem POST explicito"
  }

  if ($indexRaw -match 'method:\s*[''"]POST[''"]') {
    Add-Check "static.no-post-index" "fail" "index.html contem method POST"
  } else {
    Add-Check "static.no-post-index" "ok" "sem POST explicito"
  }

  $pageIds = @("page-home", "page-nova", "page-dashboard")
  $htmlBalFail = $false
  $htmlBalDetail = @()
  foreach ($pageId in $pageIds) {
    $bal = Test-PageDivBalance -Html $indexRaw -PageId $pageId
    if ($null -eq $bal) {
      $htmlBalFail = $true
      $htmlBalDetail += "$pageId ausente"
    } elseif (-not $bal.balanced) {
      $htmlBalFail = $true
      $htmlBalDetail += ("{0} div={1}/{2}" -f $pageId, $bal.opens, $bal.closes)
    }
  }
  $dashIdx = $indexRaw.IndexOf('id="page-dashboard"')
  $leadIdx = $indexRaw.IndexOf('id="mk-leading-row"')
  $relIdx = $indexRaw.IndexOf('id="page-relatorio"')
  if ($dashIdx -ge 0 -and $leadIdx -ge 0 -and $relIdx -ge 0) {
    if ($leadIdx -lt $dashIdx -or $leadIdx -gt $relIdx) {
      $htmlBalFail = $true
      $htmlBalDetail += "mk-leading-row fora de page-dashboard"
    }
  }
  if ($htmlBalFail) {
    Add-Check "guard.html.page-balance" "fail" (($htmlBalDetail -join "; ") + " (I22)")
  } else {
    Add-Check "guard.html.page-balance" "ok" "page-home/nova/dashboard balanceados"
  }

  $portalPath = Join-Path $root "acompanhar.html"
  if (Test-Path $portalPath) {
    $portalRaw = Get-Content -Path $portalPath -Raw -Encoding UTF8
    if ($portalRaw -notmatch 'function canonLoc_' -or $portalRaw -notmatch 'function calcStartTimestamp_') {
      Add-Check "guard.portal.canon" "fail" "acompanhar.html sem canonLoc_/calcStartTimestamp_ (I16)"
    } else {
      Add-Check "guard.portal.canon" "ok" "canonLoc_ presente"
    }
    # I202 — portal não pode ficar em ?v= antigo (Pages 1.9.158 enquanto FE 1.9.195+)
    $mkVerRaw = Get-Content -Path (Join-Path $root "mk-version.js") -Raw -Encoding UTF8
    $mkVer = if ($mkVerRaw -match "MK_VERSION\s*=\s*'([\d.]+)'") { $Matches[1] } else { "" }
    $designPortal = ""
    $designPath = Join-Path $root "mk-design.css"
    if (Test-Path $designPath) { $designPortal = Get-Content -Path $designPath -Raw -Encoding UTF8 }
    if ($mkVer -and $portalRaw -notmatch [regex]::Escape("?v=$mkVer")) {
      Add-Check "guard.portal.version" "fail" ("acompanhar.html ?v= desalinhado de mk-version $mkVer (I202)")
    } elseif ($portalRaw -notmatch 'mk-portal-foot' -or $portalRaw -notmatch 'renderEmpty_' -or $designPortal -notmatch 'mk-portal-gate-err:empty') {
      Add-Check "guard.portal.version" "fail" "portal sem melhorias I202 (foot/empty/err:empty)"
    } else {
      Add-Check "guard.portal.version" "ok" ("portal ?v=$mkVer + I202 UX")
    }
  } else {
    Add-Check "guard.portal.canon" "fail" "acompanhar.html ausente"
  }

  $sessaoPath = Join-Path $root "mk-sessao.js"
  if (Test-Path $sessaoPath) {
    $sessaoRaw = Get-Content -Path $sessaoPath -Raw -Encoding UTF8
    if ($sessaoRaw -notmatch 'function canonSessao_' -or $sessaoRaw -notmatch 'canonSessao_\(s\)') {
      Add-Check "guard.balcao.canon" "fail" "mk-sessao.js sem canonSessao_/calcRemaining canon (I16)"
    } else {
      Add-Check "guard.balcao.canon" "ok" "canonSessao_ no balcao"
    }
  } else {
    Add-Check "guard.balcao.canon" "fail" "mk-sessao.js ausente"
  }

  $gasCanon = Join-Path $root "MOVIKIDS_Code_v1.5.32_AUTH_OPERADORES_SOBRE_v1.5.31.gs"
  if (Test-Path $gasCanon) {
    $gasRaw = Get-Content -Path $gasCanon -Raw -Encoding UTF8
    if ($gasRaw -notmatch 'function buscarPortalResponsavel_[\s\S]{0,1200}timestampCanonico_') {
      Add-Check "guard.gas.portal.canon" "fail" "buscarPortalResponsavel_ sem timestampCanonico_ (I16)"
    } else {
      Add-Check "guard.gas.portal.canon" "ok" "timestampCanonico_ no portal GAS"
    }
    if ($gasRaw -notmatch 'function iniciarTimer_[\s\S]{0,3500}canonTs') {
      Add-Check "guard.gas.iniciar.clientTs" "fail" "iniciarTimer_ sem canonTs/clientTs (I20 latencia API)"
    } elseif ($gasRaw -notmatch 'function iniciarTimer_[\s\S]{0,3500}clientTs') {
      Add-Check "guard.gas.iniciar.clientTs" "fail" "iniciarTimer_ nao usa clientTs no clique (I20)"
    } else {
      Add-Check "guard.gas.iniciar.clientTs" "ok" "iniciarTimer grava instante do clique"
    }
    $novaRaw = Join-Path $root "mk-nova.js"
    if (Test-Path $novaRaw) {
      $novaJs = Get-Content -Path $novaRaw -Raw -Encoding UTF8
      if ($novaJs -match 'confirmarLocacaoEIniciar_' -or $novaJs -notmatch 'confirmarLocacaoEEnviarSms_') {
        Add-Check "guard.nova.sms.sem.autoStart" "fail" "mk-nova.js: cadastro nao pode auto-iniciar timer (I20)"
      } else {
        Add-Check "guard.nova.sms.sem.autoStart" "ok" "SMS cadastro separado do iniciarTimer"
      }
    }
    $opRaw = Join-Path $root "mk-operacao.js"
    if (Test-Path $opRaw) {
      $opJs = Get-Content -Path $opRaw -Raw -Encoding UTF8
      if ($opJs -match 'enviarBvEIniciar|pularBvEIniciar') {
        Add-Check "guard.modal.bv.sem.autoStart" "fail" "modal BV ainda acopla SMS+iniciar (I20)"
      } else {
        Add-Check "guard.modal.bv.sem.autoStart" "ok" "modal BV: SMS e iniciar separados"
      }
      if ($opJs -notmatch 'iniciarContagemDireto_') {
        Add-Check "guard.iniciar.direto" "fail" "mk-operacao sem iniciarContagemDireto_ (I20)"
      } else {
        Add-Check "guard.iniciar.direto" "ok" "inicia sem modal SMS"
      }
      if ($opJs -notmatch '_localTimerStart' -or $opJs -notmatch 'const clickTs = Date\.now\(\)') {
        Add-Check "guard.fe.iniciar.otimista" "fail" "mk-operacao sem inicio otimista clickTs/_localTimerStart (I20)"
      } else {
        Add-Check "guard.fe.iniciar.otimista" "ok" "inicio otimista no clique"
      }
    }
    $syncPath = Join-Path $root "mk-sync.js"
    if (Test-Path $syncPath) {
      $syncRaw = Get-Content -Path $syncPath -Raw -Encoding UTF8
      if ($syncRaw -notmatch '_localTimerStart' -or $syncRaw -notmatch '_iniciandoTimer') {
        Add-Check "guard.sync.localTimer" "fail" "mergeSessaoCanonica sem preservar _localTimerStart (I20)"
      } else {
        Add-Check "guard.sync.localTimer" "ok" "merge preserva instante do clique"
      }
      if ($syncRaw -notmatch 'isAtiva && \(!startTimestamp') {
        Add-Check "guard.sync.i43" "fail" "mergeSessaoCanonica sem guard Ativa sem ts (I43)"
      } else {
        Add-Check "guard.sync.i43" "ok" "merge preserva ts se Ativa sem col Y"
      }
    }
    if (Test-Path $sessaoPath) {
      $sessaoRaw2 = Get-Content -Path $sessaoPath -Raw -Encoding UTF8
      if ($sessaoRaw2 -notmatch 'function effectiveStartTs_') {
        Add-Check "guard.sessao.effectiveStart" "fail" "mk-sessao.js sem effectiveStartTs_ (I20)"
      } else {
        Add-Check "guard.sessao.effectiveStart" "ok" "calcRemaining usa effectiveStartTs_"
      }
    }
    # I20/I125d: col C vazia — appendRow legado OU setValues fullRow com '' na 3ª posição
    $salvarHoraVazia = ($gasRaw -match 'function salvarLocacao_[\s\S]{0,3500}fmtData_\(agora\),\s*''') -or
      ($gasRaw -match 'function salvarLocacao_[\s\S]{0,4500}const fullRow = \[[\s\S]{0,200}?dataFmt,\s*'''',\s*''''')
    if (-not $salvarHoraVazia) {
      Add-Check "guard.gas.salvar.horaVazia" "fail" "salvarLocacao_ grava hora na col C (I20)"
    } else {
      Add-Check "guard.gas.salvar.horaVazia" "ok" "col C vazia no cadastro"
    }
    if ($gasRaw -notmatch 'function timestampCanonico_[\s\S]{0,500}return 0') {
      Add-Check "guard.gas.timestamp.noFallback" "fail" "timestampCanonico_ sem return 0 / fallback I20"
    } elseif ($gasRaw -match 'function timestampCanonico_[\s\S]{0,500}(parseDataStr_|calcStartTimestamp_)') {
      Add-Check "guard.gas.timestamp.noFallback" "fail" "timestampCanonico_ ainda infere por data/hora (I20)"
    } else {
      Add-Check "guard.gas.timestamp.noFallback" "ok" "timestampCanonico so col Y"
    }
    # I43 — carregarInicio: r[24] exige COL_LOC_READ_ ≥28 (via getRange direto OU locSheetTail_ I155; I159e=29)
    if ($gasRaw -match 'function carregarInicio_') {
      if ($gasRaw -notmatch 'const COL_LOC_READ_\s*=\s*(\d+)') {
        Add-Check "guard.gas.carregarInicio.colY" "fail" "COL_LOC_READ_ ausente (I43)"
      } else {
        $colRead = [int]$Matches[1]
        if ($colRead -lt 28) {
          Add-Check "guard.gas.carregarInicio.colY" "fail" "COL_LOC_READ_=$colRead < 28 (I43)"
        } elseif ($gasRaw -match 'function carregarInicio_[\s\S]{0,15000}getRange\([^\)]*COL_CONTA_ID_\)[\s\S]{0,3000}r\[24\]') {
          Add-Check "guard.gas.carregarInicio.colY" "fail" "carregarInicio getRange COL_CONTA_ID_ + r[24] (I43)"
        } elseif ($gasRaw -match 'function carregarInicio_[\s\S]{0,15000}r\[24\]' -and $gasRaw -notmatch 'function carregarInicio_[\s\S]{0,15000}COL_LOC_READ_' -and $gasRaw -notmatch 'function carregarInicio_[\s\S]{0,15000}locSheetTail_') {
          Add-Check "guard.gas.carregarInicio.colY" "fail" "carregarInicio usa r[24] sem COL_LOC_READ_/locSheetTail_ (I43/I155)"
        } elseif ($gasRaw -match 'function locSheetTail_' -and $gasRaw -notmatch 'function locSheetTail_[\s\S]{0,800}COL_LOC_READ_') {
          Add-Check "guard.gas.carregarInicio.colY" "fail" "locSheetTail_ sem COL_LOC_READ_ (I43/I155)"
        } else {
          Add-Check "guard.gas.carregarInicio.colY" "ok" "COL_LOC_READ_=$colRead via locSheetTail_/carregarInicio"
        }
      }
    } else {
      Add-Check "guard.gas.carregarInicio.colY" "fail" "carregarInicio_ ausente no GAS"
    }
    if ($gasRaw -match 'function listarAtivas_[\s\S]{0,1200}getRange\([^\)]*,\s*26\)') {
      Add-Check "guard.gas.listarAtivas.colY" "fail" "listarAtivas getRange 26 cols (I43/I52)"
    } elseif ($gasRaw -notmatch 'function listarAtivas_[\s\S]{0,1200}COL_LOC_READ_' -and $gasRaw -notmatch 'function listarAtivas_[\s\S]{0,1200}locSheetTail_') {
      Add-Check "guard.gas.listarAtivas.colY" "fail" "listarAtivas sem COL_LOC_READ_/locSheetTail_ (I52/I155)"
    } else {
      Add-Check "guard.gas.listarAtivas.colY" "ok" "COL_LOC_READ_ via locSheetTail_/listarAtivas"
    }
    if ($gasRaw -notmatch 'LOC_HEADERS_') {
      Add-Check "guard.gas.validarSchema.loc28" "fail" "LOC_HEADERS_ ausente (I52)"
    } elseif ($gasRaw -notmatch 'function repararLocacoesPlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.loc28" "fail" "repararLocacoesPlanilhaAdmin ausente (I52)"
    } else {
      Add-Check "guard.gas.validarSchema.loc28" "ok" "schema LOC 28 cols + repair"
    }
    if ($gasRaw -notmatch 'function validarConfigSchema_') {
      Add-Check "guard.gas.validarSchema.config" "fail" "validarConfigSchema_ ausente (I53)"
    } elseif ($gasRaw -notmatch 'function repararConfigPlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.config" "fail" "repararConfigPlanilhaAdmin ausente (I53)"
    } elseif ($gasRaw -notmatch 'function cfgDataStartRow_') {
      Add-Check "guard.gas.validarSchema.config" "fail" "cfgDataStartRow_ ausente (I53)"
    } else {
      Add-Check "guard.gas.validarSchema.config" "ok" "CONFIG memorial + repair I53"
    }
    if ($gasRaw -notmatch 'function validarOpsSchema_') {
      Add-Check "guard.gas.validarSchema.ops" "fail" "validarOpsSchema_ ausente (I54)"
    } elseif ($gasRaw -notmatch 'function repararOperadoresSistemaPlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.ops" "fail" "repararOperadoresSistemaPlanilhaAdmin ausente (I54)"
    } elseif ($gasRaw -notmatch 'function opsDataStartRow_') {
      Add-Check "guard.gas.validarSchema.ops" "fail" "opsDataStartRow_ ausente (I54)"
    } else {
      Add-Check "guard.gas.validarSchema.ops" "ok" "OPERADORES_SISTEMA memorial + repair I54"
    }
    if ($gasRaw -notmatch 'function validarCustosSchema_') {
      Add-Check "guard.gas.validarSchema.cus" "fail" "validarCustosSchema_ ausente (I55)"
    } elseif ($gasRaw -notmatch 'function repararCustosPlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.cus" "fail" "repararCustosPlanilhaAdmin ausente (I55)"
    } elseif ($gasRaw -notmatch 'CUS_HEADERS_') {
      Add-Check "guard.gas.validarSchema.cus" "fail" "CUS_HEADERS_ ausente (I55)"
    } else {
      Add-Check "guard.gas.validarSchema.cus" "ok" "CUSTOS memorial + repair I55"
    }
    if ($gasRaw -notmatch 'function validarDashboardSchema_') {
      Add-Check "guard.gas.validarSchema.dash" "fail" "validarDashboardSchema_ ausente (I56)"
    } elseif ($gasRaw -notmatch 'function repararDashboardPlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.dash" "fail" "repararDashboardPlanilhaAdmin ausente (I56)"
    } elseif ($gasRaw -notmatch 'DASH_KPI_ROWS_') {
      Add-Check "guard.gas.validarSchema.dash" "fail" "DASH_KPI_ROWS_ ausente (I56)"
    } else {
      Add-Check "guard.gas.validarSchema.dash" "ok" "DASHBOARD memorial + audit I56"
    }
    if ($gasRaw -notmatch 'function validarFolhaSchema_') {
      Add-Check "guard.gas.validarSchema.folha" "fail" "validarFolhaSchema_ ausente (I57)"
    } elseif ($gasRaw -notmatch 'function repararFolhaPlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.folha" "fail" "repararFolhaPlanilhaAdmin ausente (I57)"
    } elseif ($gasRaw -notmatch 'FOLHA_KEY_CELLS_') {
      Add-Check "guard.gas.validarSchema.folha" "fail" "FOLHA_KEY_CELLS_ ausente (I57)"
    } else {
      Add-Check "guard.gas.validarSchema.folha" "ok" "FOLHA memorial + audit I57"
    }
    if ($gasRaw -notmatch 'function validarInvestimentoSchema_') {
      Add-Check "guard.gas.validarSchema.inv" "fail" "validarInvestimentoSchema_ ausente (I58)"
    } elseif ($gasRaw -notmatch 'function repararInvestimentoPlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.inv" "fail" "repararInvestimentoPlanilhaAdmin ausente (I58)"
    } elseif ($gasRaw -notmatch 'INV_HEADERS_') {
      Add-Check "guard.gas.validarSchema.inv" "fail" "INV_HEADERS_ ausente (I58)"
    } else {
      Add-Check "guard.gas.validarSchema.inv" "ok" "INVESTIMENTO memorial + repair I58"
    }
    if ($gasRaw -notmatch 'function validarResponsaveisSchema_') {
      Add-Check "guard.gas.validarSchema.resp" "fail" "validarResponsaveisSchema_ ausente (I59)"
    } elseif ($gasRaw -notmatch 'function repararResponsaveisPlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.resp" "fail" "repararResponsaveisPlanilhaAdmin ausente (I59)"
    } elseif ($gasRaw -notmatch 'RESP_HEADERS_') {
      Add-Check "guard.gas.validarSchema.resp" "fail" "RESP_HEADERS_ ausente (I59)"
    } else {
      Add-Check "guard.gas.validarSchema.resp" "ok" "RESPONSAVEIS header + audit I59"
    }
    if ($gasRaw -notmatch 'function validarRelatoriosSchema_') {
      Add-Check "guard.gas.validarSchema.rel" "fail" "validarRelatoriosSchema_ ausente (I60)"
    } elseif ($gasRaw -notmatch 'function repararRelatoriosPlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.rel" "fail" "repararRelatoriosPlanilhaAdmin ausente (I60)"
    } elseif ($gasRaw -notmatch 'REL_HEADERS_') {
      Add-Check "guard.gas.validarSchema.rel" "fail" "REL_HEADERS_ ausente (I60)"
    } else {
      Add-Check "guard.gas.validarSchema.rel" "ok" "RELATORIOS header + audit I60"
    }
    if ($gasRaw -notmatch 'function validarAuditoriaSchema_') {
      Add-Check "guard.gas.validarSchema.aud" "fail" "validarAuditoriaSchema_ ausente (I61)"
    } elseif ($gasRaw -notmatch 'function repararAudCamada4PlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.aud" "fail" "repararAudCamada4PlanilhaAdmin ausente (I61)"
    } elseif ($gasRaw -notmatch 'AUD_HEADERS_') {
      Add-Check "guard.gas.validarSchema.aud" "fail" "AUD_HEADERS_ ausente (I61)"
    } else {
      Add-Check "guard.gas.validarSchema.aud" "ok" "Camada 4 AUD_* I61"
    }
    if ($gasRaw -notmatch 'function validarColaboradoresRhSchema_') {
      Add-Check "guard.gas.validarSchema.rh" "fail" "validarColaboradoresRhSchema_ ausente (I62)"
    } elseif ($gasRaw -notmatch 'function repararRhCamada5PlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.rh" "fail" "repararRhCamada5PlanilhaAdmin ausente (I62)"
    } elseif ($gasRaw -notmatch 'COLAB_RH_HEADERS_') {
      Add-Check "guard.gas.validarSchema.rh" "fail" "COLAB_RH_HEADERS_ ausente (I62)"
    } else {
      Add-Check "guard.gas.validarSchema.rh" "ok" "Camada 5 RH P0 I62"
    }
    if ($gasRaw -notmatch 'COL_COLAB_RH_READ_\s*=\s*20') {
      Add-Check "guard.i159q.rh.unidade" "fail" "COL_COLAB_RH_READ_=20 ausente (I159q)"
    } elseif ($gasRaw -notmatch 'COL_OPS_READ_\s*=\s*9') {
      Add-Check "guard.i159q.rh.unidade" "fail" "COL_OPS_READ_=9 ausente (I159q)"
    } elseif ($gasRaw -notmatch 'backfillUnidadeIdColabRhCore_') {
      Add-Check "guard.i159q.rh.unidade" "fail" "backfillUnidadeIdColabRhCore_ ausente (I159q)"
    } else {
      Add-Check "guard.i159q.rh.unidade" "ok" "RH+OPS unidade_id (I159q)"
    }
    if ($gasRaw -notmatch 'function validarEscalaSchema_') {
      Add-Check "guard.gas.validarSchema.rhResto" "fail" "validarEscalaSchema_ ausente (I63)"
    } elseif ($gasRaw -notmatch 'function repararRhCamada5RestoPlanilhaAdmin_') {
      Add-Check "guard.gas.validarSchema.rhResto" "fail" "repararRhCamada5RestoPlanilhaAdmin ausente (I63)"
    } elseif ($gasRaw -notmatch 'ESCALA_HEADERS_') {
      Add-Check "guard.gas.validarSchema.rhResto" "fail" "ESCALA_HEADERS_ ausente (I63)"
    } elseif ($gasRaw -notmatch '/\^-\?\\d\+h\\d\{2\}\$/') {
      Add-Check "guard.gas.validarSchema.rhResto" "fail" "auditBancoHoras saldo negativo ausente (I63)"
    } else {
      Add-Check "guard.gas.validarSchema.rhResto" "ok" "Camada 5 RH resto I63"
    }
    if ($gasRaw -match "PIN admin 1416") {
      Add-Check "guard.pin.leak.gas" "fail" "GAS ainda cita PIN 1416 em erro (I64)"
    } else {
      Add-Check "guard.pin.leak.gas" "ok" "Erros GAS sem PIN literal I64"
    }
    $hdrM = [regex]::Match($gasRaw, 'Apps Script v([0-9]+\.[0-9]+\.[0-9]+)')
    $pingM = [regex]::Match($gasRaw, "function ping_\(\)[\s\S]{0,400}versao:\s*'v([0-9]+\.[0-9]+\.[0-9]+)'")
    if ($hdrM.Success -and $pingM.Success) {
      if ($hdrM.Groups[1].Value -ne $pingM.Groups[1].Value) {
        Add-Check "guard.gas.ping.versao" "fail" "header v$($hdrM.Groups[1].Value) != ping_ v$($pingM.Groups[1].Value)"
      } else {
        Add-Check "guard.gas.ping.versao" "ok" "ping_ alinhado ao header"
      }
    } else {
      Add-Check "guard.gas.ping.versao" "warn" "nao foi possivel comparar header x ping_"
    }
    $fePinLeak = @(
      (Get-Content (Join-Path $root "index.html") -Raw),
      (Get-Content (Join-Path $root "gestao-pessoas.html") -Raw),
      (Get-Content (Join-Path $root "mk-gestao-pessoas-ui.js") -Raw)
    ) -join ""
    if ($fePinLeak -match '1416') {
      Add-Check "guard.pin.leak.fe" "fail" "PIN 1416 em index/gestao-pessoas/ui (I64)"
    } else {
      Add-Check "guard.pin.leak.fe" "ok" "UI producao sem PIN literal I64"
    }
    # I49 — VA teto R$400: gpVaMensalColab_ deve retornar teto (va_diario*só para log/trava)
    if ($gasRaw -notmatch 'function gpVaMensalTeto_') {
      Add-Check "guard.va.teto400" "fail" "gpVaMensalTeto_ ausente (I49)"
    } elseif ($gasRaw -notmatch 'TRAVA va_diario planilha infla VA') {
      Add-Check "guard.va.teto400" "fail" "trava VA planilha ausente (I49)"
    } elseif ($gasRaw -match 'function gpVaMensalColab_[\s\S]{0,600}return\s+teto') {
      Add-Check "guard.va.teto400" "ok" "VA mensal = teto memorial 400"
    } elseif ($gasRaw -match 'function gpVaMensalColab_[\s\S]{0,400}return[\s\S]{0,80}vaDiario \* gpVaDiasBase_') {
      Add-Check "guard.va.teto400" "fail" "gpVaMensalColab_ retorna va_diario*dias (I49 regressao 520)"
    } else {
      Add-Check "guard.va.teto400" "fail" "gpVaMensalColab_ sem return teto (I49)"
    }
    # I181 — par FSS Raykelly+Karen; Julia/Jennifer fora do pote
    if ($gasRaw -match 'META_BONUS_PAR_IDS_\s*=\s*\{\s*3:\s*4') {
      Add-Check "guard.meta.par.fss" "fail" "par ainda Raykelly+Julia (3:4) — deve ser 3:5 Karen (I181)"
    } elseif ($gasRaw -notmatch 'META_BONUS_PAR_IDS_\s*=\s*\{\s*3:\s*5\s*,\s*5:\s*3') {
      Add-Check "guard.meta.par.fss" "fail" "META_BONUS_PAR_IDS_ nao e Raykelly+Karen 3:5 (I181)"
    } elseif ($gasRaw -notmatch 'META_SEM_BONUS_IDS_\s*=\s*\{\s*4:\s*true\s*,\s*6:\s*true') {
      Add-Check "guard.meta.par.fss" "fail" "META_SEM_BONUS_IDS_ deve excluir Julia(4)+Jennifer(6)"
    } else {
      Add-Check "guard.meta.par.fss" "ok" "FSS par Raykelly+Karen (3:5); Julia/Jennifer sem meta"
    }
    # Meta 35 a partir de 01/01/2027
    if ($gasRaw -notmatch 'META_LOC_TURNO_2027_\s*=\s*35') {
      Add-Check "guard.meta.35.2027" "fail" "META_LOC_TURNO_2027_ deve ser 35"
    } elseif ($gasRaw -notmatch 'META_LOC_2027_INICIO_CMP_\s*=\s*''20270101''') {
      Add-Check "guard.meta.35.2027" "fail" "corte da meta 35 deve ser 20270101"
    } elseif ($gasRaw -notmatch 'function metaLocTurnoNaData_') {
      Add-Check "guard.meta.35.2027" "fail" "metaLocTurnoNaData_ ausente"
    } else {
      Add-Check "guard.meta.35.2027" "ok" "meta 35 a partir de 01/01/2027"
    }
    # I51 — falta automatica em dia de escala sem ponto; abono so ADM
    if ($gasRaw -notmatch "sit = 'Falta'") {
      Add-Check "guard.faltas.auto" "fail" "jornada sem Falta auto (I51)"
    } elseif ($gasRaw -notmatch 'function abonarFaltaRhAdmin_') {
      Add-Check "guard.faltas.auto" "fail" "abonarFaltaRhAdmin ausente"
    } elseif ($gasRaw -notmatch 'function salvarPontoRhAdmin_') {
      Add-Check "guard.faltas.auto" "fail" "salvarPontoRhAdmin ausente"
    } else {
      Add-Check "guard.faltas.auto" "ok" "falta auto + abono ADM"
    }
    if ($gasRaw -notmatch 'function importarResponsaveisAdmin_') {
      Add-Check "guard.k1.import" "fail" "importarResponsaveisAdmin_ ausente (Pacote K.1)"
    } else {
      Add-Check "guard.k1.import" "ok" "import K.1 presente no GAS"
    }
    # I120b — comandoOperacional: FE sempre manda _t; cache so busta com force/nocache
    if ($gasRaw -match 'function comandoOperacional_\([\s\S]{0,600}const bust = String\(\(p && p\._t\)') {
      Add-Check "guard.i120.comando.cache" "fail" "comandoOperacional_ ainda bustar cache por _t (I120b)"
    } elseif ($gasRaw -notmatch 'comandoOp_v2_') {
      Add-Check "guard.i120.comando.cache" "fail" "comandoOp_v2_ ausente (I120b)"
    } elseif ($gasRaw -notmatch 'forceBust') {
      Add-Check "guard.i120.comando.cache" "fail" "forceBust ausente em comandoOperacional_ (I120b)"
    } else {
      Add-Check "guard.i120.comando.cache" "ok" "comando cache ignora _t (force=1)"
    }
    if ($gasRaw -notmatch 'gp_painel_adm_lite_') {
      Add-Check "guard.i120.painel.lite" "fail" "cache/invalidate lite painel ausente (I120)"
    } elseif ($gasRaw -notmatch 'gpLoadContext_\(\{\s*lite:\s*lite\s*\}\)') {
      Add-Check "guard.i120.painel.lite" "fail" "gpLoadContext_ lite nao usado no painel (I120b)"
    } else {
      Add-Check "guard.i120.painel.lite" "ok" "painel lite + loadContext slim"
    }
    if ($gasRaw -notmatch 'I120b: s[oó] escreve se divergir') {
      Add-Check "guard.i120.julia.idempotent" "fail" "gpSyncJuliaPadrao_ sem sync idempotente (I120b)"
    } else {
      Add-Check "guard.i120.julia.idempotent" "ok" "Julia sync so escreve se divergir"
    }
    if ($gasRaw -notmatch 'caixaIncluiAbertas') {
      Add-Check "guard.i117.caixa.abertas" "fail" "caixaIncluiAbertas ausente (I117 pay-first)"
    } else {
      Add-Check "guard.i117.caixa.abertas" "ok" "resumoDia inclui Ativa/Pendente"
    }
    # I121 — kpiMes/leading mesma regra pay-first; invalidate dash em escritas
    if ($gasRaw -notmatch 'function invalidateDashCaches_') {
      Add-Check "guard.i121.dash.invalidate" "fail" "invalidateDashCaches_ ausente (I121)"
    } elseif ($gasRaw -notmatch 'invalidateInicioResumoCache_[\s\S]{0,900}invalidateDashCaches_') {
      Add-Check "guard.i121.dash.invalidate" "fail" "escritas nao invalidam dash/comando (I121)"
    } else {
      Add-Check "guard.i121.dash.invalidate" "ok" "kpiMes+comando invalidados em escrita"
    }
    if ($gasRaw -notmatch 'I121: pay-first — Ativa/Pendente já pagas \(paridade I117') {
      Add-Check "guard.i121.kpi.payfirst" "fail" "kpiMes ainda so Encerrada (I121)"
    } elseif ($gasRaw -notmatch 'function calcLeadingDiaPatch_[\s\S]{0,2000}Ativa') {
      Add-Check "guard.i121.kpi.payfirst" "fail" "calcLeadingDiaPatch_ sem Ativa (I121)"
    } else {
      Add-Check "guard.i121.kpi.payfirst" "ok" "kpiMes+leading incluem Ativa/Pendente"
    }
  } else {
    Add-Check "guard.gas.portal.canon" "warn" ".gs canonico nao encontrado"
  }

  # I158 — relatório Golden no FE via kpiMes (sem Cancelada); sem depender de Nova versão GAS
  $adminJsI158 = Join-Path $root "mk-admin.js"
  if (Test-Path $adminJsI158) {
    $adminI158 = Get-Content -Path $adminJsI158 -Raw -Encoding UTF8
    if ($adminI158 -notmatch 'function mkHtmlRelatorioGoldenFromKpi_') {
      Add-Check "guard.i158.fe.golden" "fail" "mkHtmlRelatorioGoldenFromKpi_ ausente (I158 FE)"
    } elseif ($adminI158 -notmatch 'carregarPreviewRelatorio[\s\S]{0,1200}mkHtmlRelatorioGoldenFromKpi_') {
      Add-Check "guard.i158.fe.golden" "fail" "preview Golden ainda usa so buscarPreviewRelatorio GAS (I158)"
    } elseif ($adminI158 -match 'async function enviarRelatorioEmail[\s\S]{0,800}action:\s*[''\"]gerarRelatorio[''\"]') {
      Add-Check "guard.i158.fe.golden" "fail" "enviarRelatorioEmail ainda chama gerarRelatorio GAS (conta Cancelada) (I158)"
    } else {
      Add-Check "guard.i158.fe.golden" "ok" "Golden FE via kpiMes sem Cancelada (I158)"
    }
  }

  # I159 — multi-unidade (catálogo + hub; La Ville com preços FE)
  $uniJs = Join-Path $root "mk-unidades.js"
  if (-not (Test-Path $uniJs)) {
    Add-Check "guard.i159.fe.unidades" "fail" "mk-unidades.js ausente (I159)"
  } else {
    $uniRaw = Get-Content -Path $uniJs -Raw -Encoding UTF8
    $idxRawI159 = Get-Content -Path (Join-Path $root "index.html") -Raw -Encoding UTF8
    if ($uniRaw -notmatch 'laville' -or $uniRaw -notmatch 'mkUnidadeId_' -or $uniRaw -notmatch 'PRECOS_BRINQUEDOS_LV_' -or $uniRaw -notmatch 'PRECOS_DINOS_LV_') {
      Add-Check "guard.i159.fe.unidades" "fail" "catalogo/precos La Ville incompleto (I159)"
    } elseif ($idxRawI159 -notmatch 'mk-unidades\.js' -or $idxRawI159 -notmatch 'mk-hub-unidades') {
      Add-Check "guard.i159.fe.unidades" "fail" "hub/index sem seletor unidade (I159)"
    } else {
      Add-Check "guard.i159.fe.unidades" "ok" "hub multi-unidade + precos La Ville FE (I159b)"
    }
  }

  # I203/I203b — Golden preços=LV; frota própria (4 pelúcias + 2 dinos); FE fallback sem tabela antiga
  $globalsI203 = Join-Path $root "mk-globals.js"
  $homeI203 = Join-Path $root "mk-home.js"
  $gasI203Path = Join-Path $root "MOVIKIDS_Code_v1.5.32_AUTH_OPERADORES_SOBRE_v1.5.31.gs"
  if ((Test-Path $globalsI203) -and (Test-Path $homeI203) -and (Test-Path $gasI203Path) -and (Test-Path $uniJs)) {
    $gRaw203 = Get-Content -Path $globalsI203 -Raw -Encoding UTF8
    $hRaw203 = Get-Content -Path $homeI203 -Raw -Encoding UTF8
    $gas203 = Get-Content -Path $gasI203Path -Raw -Encoding UTF8
    $uni203 = Get-Content -Path $uniJs -Raw -Encoding UTF8
    $avulso203 = ""
    $avulsoPath = Join-Path $root "mk-avulso.js"
    if (Test-Path $avulsoPath) { $avulso203 = Get-Content -Path $avulsoPath -Raw -Encoding UTF8 }
    if ($gRaw203 -match "'10min':\{v:12," -or $gRaw203 -notmatch "'Dino':") {
      Add-Check "guard.i203.fe.precos" "fail" "mk-globals PRECOS ainda tabela antiga ou sem Dino (I203)"
    } elseif ($hRaw203 -notmatch "Dino 01" -or $hRaw203 -notmatch "Pelúcia 04" -or $uni203 -notmatch "Pelúcia 04" -or $uni203 -notmatch "Dino 01") {
      Add-Check "guard.i203.fe.frota" "fail" "fallback frota Golden sem 4 pelúcias + 2 dinos (I203b)"
    } elseif ($gas203 -notmatch "'Pelúcia 04'" -or $gas203 -notmatch "'Dino 01'" -or $gas203 -notmatch "alinharGoldenLavilleConfigAdmin_" -or $gas203 -notmatch "nPel !== 4") {
      Add-Check "guard.i203.gas.frota" "fail" "GAS VEICULOS/alinhar sem trava 4 pelúcias (I203b)"
    } elseif ($avulso203 -notmatch 'mkAvulsoTiposDaUnidade_' -or ($avulso203 -notmatch 'labels\.Dino' -and $avulso203 -notmatch '🦖 Dino')) {
      Add-Check "guard.i203.fe.avulso" "fail" "mk-avulso Golden sem Dino (I203c)"
    } elseif ($gas203 -notmatch 'p\.valorPlano !== undefined') {
      Add-Check "guard.i203.gas.corrigir" "fail" "corrigirFinanceiro sem valorPlano (I203c)"
    } else {
      Add-Check "guard.i203.paridade" "ok" "FE+GAS+avulso Golden Dino · 4 pelúcias · corrigir valorPlano"
    }
  } else {
    Add-Check "guard.i203.paridade" "fail" "arquivos I203 ausentes"
  }

  $gasCanon = Join-Path $root "MOVIKIDS_Code_v1.5.32_AUTH_OPERADORES_SOBRE_v1.5.31.gs"
  if (Test-Path $gasCanon) {
    $gasRawI159 = Get-Content -Path $gasCanon -Raw -Encoding UTF8
    if ($gasRawI159 -notmatch 'OPERACAO_CONFIG_LAVILLE_' -or $gasRawI159 -notmatch 'PRECOS_LAVILLE_BRINQUEDOS_' -or $gasRawI159 -notmatch 'unidadeIdFromVeiculo_') {
      Add-Check "guard.i159.gas.laville" "fail" "GAS sem config La Ville por unidade (I159c)"
    } elseif ($gasRawI159 -match "laville:\s*\{[^}]*ativa:\s*false") {
      Add-Check "guard.i159.gas.laville" "fail" "La Ville ainda inativa no GAS (I159c)"
    } else {
      Add-Check "guard.i159.gas.laville" "ok" "GAS La Ville precos/frota por unidadeId (I159c)"
    }
    if ($gasRawI159 -notmatch "'unidade_id'" -or $gasRawI159 -notmatch 'function unidadeIdOfRow_' -or $gasRawI159 -notmatch 'function locRowMatchesUnidade_' -or $gasRawI159 -notmatch 'const COL_LOC_READ_\s*=\s*29') {
      Add-Check "guard.i159e.gas.unidade_id" "fail" "GAS sem schema/filtro unidade_id (I159e)"
    } else {
      Add-Check "guard.i159e.gas.unidade_id" "ok" "LOCACOES unidade_id + filtro (I159e)"
    }
  }

  $holdJs = Join-Path $root "mk-holding.js"
  $uniJs = Join-Path $root "mk-unidades.js"
  if ((Test-Path $holdJs) -and (Test-Path $uniJs)) {
    $holdRaw = Get-Content -Path $holdJs -Raw -Encoding UTF8
    $uniRaw = Get-Content -Path $uniJs -Raw -Encoding UTF8
    if ($uniRaw -notmatch 'mkUnidadeFiltroAdm_' -or $uniRaw -notmatch "unidadeId:\s*'all'" -or $holdRaw -notmatch 'mkHoldingSetFiltroCaixa_') {
      Add-Check "guard.i159e.fe.filtro" "fail" "FE sem filtro ADM all|golden|laville (I159e)"
    } else {
      Add-Check "guard.i159e.fe.filtro" "ok" "FE holding filtro + apiParams all (I159e)"
    }
  }

  $dualJs = Join-Path $root "mk-dual-ui.js"
  $homeJsI159f = Join-Path $root "mk-home.js"
  $gasForI159f = Join-Path $root "MOVIKIDS_Code_v1.5.32_AUTH_OPERADORES_SOBRE_v1.5.31.gs"
  if ((Test-Path $dualJs) -and (Test-Path $homeJsI159f) -and (Test-Path $gasForI159f)) {
    $dualRaw = Get-Content -Path $dualJs -Raw -Encoding UTF8
    $homeRawI159f = Get-Content -Path $homeJsI159f -Raw -Encoding UTF8
    $gasRawI159f = Get-Content -Path $gasForI159f -Raw -Encoding UTF8
    if ($dualRaw -notmatch 'mkDualMountPills_' -or $homeRawI159f -notmatch 'arguments\.length >= 1') {
      Add-Check "guard.i159f.fe.dual" "fail" "FE dual UI / contas strict ausente (I159f)"
    } elseif ($gasRawI159f -notmatch 'uidFilterOpt') {
      Add-Check "guard.i159f.gas.resumo" "fail" "resumoDia sem filtro unidade (I159f)"
    } elseif ($gasRawI159f -notmatch "'unidade_id'" -or $gasRawI159f -notmatch 'COL_CUS_READ_\s*=\s*7') {
      Add-Check "guard.i159f.gas.custos" "fail" "CUSTOS sem unidade_id (I159f)"
    } else {
      Add-Check "guard.i159f.fe.dual" "ok" "dual UI + contas strict + resumo/CUSTOS por unidade (I159f)"
    }
  }

  # I159g — holding nao perde encHoje ao filtrar balcao; merge por unidade no sync
  $homeI159g = Join-Path $root "mk-home.js"
  $syncI159g = Join-Path $root "mk-sync.js"
  if ((Test-Path $homeI159g) -and (Test-Path $syncI159g)) {
    $homeRawG = Get-Content -Path $homeI159g -Raw -Encoding UTF8
    $syncRawG = Get-Content -Path $syncI159g -Raw -Encoding UTF8
    if ($homeRawG -notmatch 'guardar TODAS as encerradas' -and $homeRawG -notmatch 'I159g fix') {
      Add-Check "guard.i159g.fe.enc" "fail" "mkUpdateEncHojeKpis_ ainda filtra encHoje global (I159g)"
    } elseif ($syncRawG -notmatch 'function mkMergeListaPorUnidade_') {
      Add-Check "guard.i159g.fe.merge" "fail" "mkMergeListaPorUnidade_ ausente (I159g)"
    } else {
      Add-Check "guard.i159g.fe.holding" "ok" "encHoje completo + merge sync por unidade (I159g)"
    }
    # I165 — chip Caixa hoje La Ville não herda statsHoje Golden
    if ($homeRawG -notmatch 'I165:\s*lista explícita vazia' -and $homeRawG -notmatch 'explicit\) return 0') {
      Add-Check "guard.i165.fe.chip" "fail" "mkSessoesEncHoje_ ainda herda statsHoje com lista vazia (I165)"
    } elseif ($syncRawG -notmatch 'I165:\s*statsHoje é da unidade' -and $syncRawG -notmatch 'I170:\s*statsHoje sempre recalculado' -and $syncRawG -notmatch 'sliceEnc') {
      Add-Check "guard.i165.fe.sync" "fail" "sync statsHoje.nSessoes sem fatia por unidade (I165/I170)"
    } else {
      Add-Check "guard.i165.fe.caixa-unidade" "ok" "chip/caixa balcão não mistura Golden→La Ville (I165)"
    }
    # I170 — isolamento fail-closed multi-loja
    $uniRawG = ""
    $uniJsG = Join-Path $root "mk-unidades.js"
    if (Test-Path $uniJsG) { $uniRawG = Get-Content -Path $uniJsG -Raw -Encoding UTF8 }
    $histRawG = ""
    $histJsG = Join-Path $root "mk-historico.js"
    if (Test-Path $histJsG) { $histRawG = Get-Content -Path $histJsG -Raw -Encoding UTF8 }
    $coreRawG = ""
    $coreJsG = Join-Path $root "mk-core.js"
    if (Test-Path $coreJsG) { $coreRawG = Get-Content -Path $coreJsG -Raw -Encoding UTF8 }
    if ($uniRawG -notmatch 'mkIsBalcaoEstrito_|mkStatsHojeSeguro_' -or $syncRawG -notmatch 'I170:\s*balcão = só dados' -or $coreRawG -notmatch 'I170 fail-closed' -or $histRawG -notmatch 'histFiltroUnidade_') {
      Add-Check "guard.i170.fe.isolamento" "fail" "I170 fail-closed multi-loja incompleto (balcão/stats/hist/tile)"
    } else {
      Add-Check "guard.i170.fe.isolamento" "ok" "balcão estrito + stats tag + hist/tile fail-closed (I170)"
    }
    # I183 — Holding celular: KPIs via resumoDia(all), não só encHoje de 1 loja
    $navRawG = ""
    $navJsG = Join-Path $root "mk-nav.js"
    if (Test-Path $navJsG) { $navRawG = Get-Content -Path $navJsG -Raw -Encoding UTF8 }
    $holdRawG = ""
    $holdJsG = Join-Path $root "mk-holding.js"
    if (Test-Path $holdJsG) { $holdRawG = Get-Content -Path $holdJsG -Raw -Encoding UTF8 }
    if ($holdRawG -notmatch 'mkHoldingHydrateKpis_' -or $holdRawG -notmatch 'resumoDia' -or $navRawG -notmatch 'mkHoldingHydrateKpis_' -or $uniRawG -notmatch 'mkHoldingHydrateKpis_') {
      Add-Check "guard.i183.fe.holding-hydrate" "fail" "Holding sem hydrate resumoDia (I183) — Golden zera no celular"
    } else {
      Add-Check "guard.i183.fe.holding-hydrate" "ok" "Holding hidrata KPIs dual via resumoDia (I183)"
    }
    # I183b — unidadeId all DEPOIS do authP + não colapsar all→golden no operadorApiParams
    $authRawI183b = ""
    $authJsI183b = Join-Path $root "mk-auth.js"
    if (Test-Path $authJsI183b) { $authRawI183b = Get-Content -Path $authJsI183b -Raw -Encoding UTF8 }
    $holdAllAfter = ($holdRawG.Contains("Object.assign({}, authP, { action: 'resumoDia'")) -and ($holdRawG.Contains("unidadeId: 'all'"))
    $authKeepAll = ($authRawI183b.Contains('I183b')) -and (-not $authRawI183b.Contains("if (!out.unidadeId || out.unidadeId === 'all')"))
    $holdEncList = ($holdRawG.Contains('Encerradas hoje')) -and ($holdRawG.Contains('encRowHtml_'))
    if (-not $holdAllAfter -or -not $authKeepAll -or -not $holdEncList) {
      Add-Check "guard.i183b.fe.holding-all" "fail" "I183b: all depois do auth / keep all / Encerradas holding incompleto"
    } else {
      Add-Check "guard.i183b.fe.holding-all" "ok" "Holding força all pos-auth + Encerradas dual (I183b)"
    }
    # I185 — Receita dia a dia: cache completo + Ver força rede (anti 5 dias no celular)
    $admRawI185 = ""
    $admJsI185 = Join-Path $root "mk-admin.js"
    if (Test-Path $admJsI185) { $admRawI185 = Get-Content -Path $admJsI185 -Raw -Encoding UTF8 }
    $rdV2 = $admRawI185.Contains('mk_rd_fat_v2_') -and $admRawI185.Contains('rdFatCompleto_') -and $admRawI185.Contains('rdDiasNoMes_')
    $rdVer = ($admRawI185.Contains('forceNet: true') -or $admRawI185.Contains('forceNet:true')) -and $admRawI185.Contains('rd-btn-ver')
    if (-not $rdV2 -or -not $rdVer) {
      Add-Check "guard.i185.fe.receita-diaria" "fail" "I185 receita dia a dia: cache v2/completo/Ver forceNet incompleto"
    } else {
      Add-Check "guard.i185.fe.receita-diaria" "ok" "Receita dia a dia cache completo + Ver forceNet (I185)"
    }
    # I186 — filtros/pills/Ver: remount + forceNet só no Ver + unidadeId pos-auth + cache por loja
    $rdMount = $admRawI185.Contains('rdMountPills_') -and $admRawI185.Contains('mkReceitaDiariaOnFiltro_')
    $rdForceOnly = $admRawI185.Contains('const forceNet = opts.forceNet === true')
    $rdUidAfter = $admRawI185.Contains('Object.assign({}, authP') -and $admRawI185.Contains('unidadeId: uid')
    $rdMatch = $admRawI185.Contains('rdMatchUid_') -and $admRawI185.Contains('window.carregarReceitaDiaria')
    if (-not $rdMount -or -not $rdForceOnly -or -not $rdUidAfter -or -not $rdMatch) {
      Add-Check "guard.i186.fe.receita-filtros" "fail" "I186 receita filtros/Ver/pills/unidade incompleto"
    } else {
      Add-Check "guard.i186.fe.receita-filtros" "ok" "Receita dia a dia pills+filtro+Ver (I186)"
    }
    # I171 — sessão operador por loja
    $gasRawG = ""
    $gasJsG = Join-Path $root "MOVIKIDS_Code_v1.5.32_AUTH_OPERADORES_SOBRE_v1.5.31.gs"
    if (Test-Path $gasJsG) { $gasRawG = Get-Content -Path $gasJsG -Raw -Encoding UTF8 }
    $authRawG = ""
    $authJsG = Join-Path $root "mk-auth.js"
    if (Test-Path $authJsG) { $authRawG = Get-Content -Path $authJsG -Raw -Encoding UTF8 }
    if ($gasRawG -notmatch 'MK_SESSAO_OPERADOR_KEY_PREFIX_|sessaoUnidadeCanon_|I171' -or $authRawG -notmatch 'mkAuthUnidadeLoginParams_') {
      Add-Check "guard.i171.sessao.unidade" "fail" "I171 sessao por loja incompleto (GAS prefix / FE unidade login)"
    } else {
      Add-Check "guard.i171.sessao.unidade" "ok" "sessao operador namespaced por unidade (I171)"
    }
    # I180 — escritas/sync usam loja aberta (não sessão de login do admin)
    $fnOpParams = [regex]::Match($authRawG, 'operadorApiParams_\s*=\s*function[\s\S]{0,1200}?return out;')
    $opBody = if ($fnOpParams.Success) { $fnOpParams.Value } else { '' }
    if (-not $opBody -or $opBody -notmatch 'I180' -or $opBody -match 'if\s*\(\s*s\.unidadeId\s*\)\s*out\.unidadeId\s*=\s*s\.unidadeId') {
      Add-Check "guard.i180.fe.unidade-escrita" "fail" "operadorApiParams_ ainda sobrescreve unidadeId com sessão (I180)"
    } else {
      Add-Check "guard.i180.fe.unidade-escrita" "ok" "escritas/sync usam loja aberta, nao sessao login (I180)"
    }
    # I172 — listarHistorico filtra unidade_id (não vaza Golden→La Ville)
    $fnHist = [regex]::Match($gasRawG, 'function listarHistorico_\([\s\S]{0,14000}?function salvarCusto_')
    $histBody = if ($fnHist.Success) { $fnHist.Value } else { '' }
    if (-not $histBody -or $histBody -notmatch 'hist_v39_u' -or $histBody -notmatch 'I172' -or $histBody -notmatch 'locRowMatchesUnidade_' -or $histBody -notmatch 'unidadeIdFilterFrom_' -or $histBody -notmatch 'COL_LOC_READ_') {
      Add-Check "guard.i172.gas.historico" "fail" "listarHistorico_ sem filtro/cache por unidade (I172)"
    } else {
      Add-Check "guard.i172.gas.historico" "ok" "historico GAS filtra unidade_id + cache por loja (I172)"
    }
    # I173 — comandoOperacional passa uid ao builder
    if ($gasRawG -notmatch 'function buildPainelComandoOperacional_\(uidFilterOpt\)' -or $gasRawG -notmatch 'buildPainelComandoOperacional_\(uidCmd\)' -or $gasRawG -notmatch 'comandoOp_v3_') {
      Add-Check "guard.i173.gas.comando" "fail" "comandoOperacional builder sem uid / cache v3 (I173)"
    } else {
      Add-Check "guard.i173.gas.comando" "ok" "comando builder recebe uid + cache v3 (I173)"
    }
    # I174 — conta mestre por unidade
    if ($gasRawG -notmatch 'function findContaMestreParaNovaLoc_\(telefone, dataFmt, agora, unidadeIdOpt\)' -or $gasRawG -notmatch 'findContaMestreParaNovaLoc_\(telefone, dataFmt, agora, uid\)') {
      Add-Check "guard.i174.gas.conta" "fail" "findContaMestre sem unidadeId (I174)"
    } else {
      Add-Check "guard.i174.gas.conta" "ok" "conta mestre filtrada por loja (I174)"
    }
    # I175/I178 — leading + kpiMes COL_LOC_READ_
    if ($gasRawG -notmatch 'function calcLeadingDiaPatch_\(mes, ano, uidFilterOpt\)') {
      Add-Check "guard.i175.gas.leading" "fail" "calcLeadingDiaPatch sem uid (I175)"
    } else {
      Add-Check "guard.i175.gas.leading" "ok" "leading por unidade (I175)"
    }
    $fnKpi = [regex]::Match($gasRawG, 'function buildKpiMesPayload_\([\s\S]{0,2500}?locRowMatchesUnidade_')
    if (-not $fnKpi.Success -or $fnKpi.Value -notmatch 'COL_LOC_READ_') {
      Add-Check "guard.i178.gas.kpiCols" "fail" "kpiMes getRange sem COL_LOC_READ_ (I178)"
    } else {
      Add-Check "guard.i178.gas.kpiCols" "ok" "kpiMes le COL_LOC_READ_ (I178)"
    }
    # I176 — custos historico
    if ($gasRawG -notmatch 'cusHist_v2_u' -or $gasRawG -notmatch 'I176') {
      Add-Check "guard.i176.gas.custosHist" "fail" "listarCustosHistorico sem filtro unidade (I176)"
    } else {
      Add-Check "guard.i176.gas.custosHist" "ok" "custos historico por unidade (I176)"
    }
  }

  $adminJs = Join-Path $root "mk-admin.js"
  if (Test-Path $adminJs) {
    $adminRaw = Get-Content -Path $adminJs -Raw -Encoding UTF8
    if ($adminRaw -notmatch 'function mkSyncKpiHojeFromComando_') {
      Add-Check "guard.i121.fe.sync" "fail" "mkSyncKpiHojeFromComando_ ausente (I121)"
    } elseif ($adminRaw -notmatch 'KPI_DASH_CACHE_TTL_CORRENTE_MS') {
      Add-Check "guard.i121.fe.sync" "fail" "TTL kpi corrente ausente (I121)"
    } else {
      Add-Check "guard.i121.fe.sync" "ok" "Meta/graficos sync com Centro de comando"
    }
  }
  # I122 — carregarInicio nao busta cache por _t; FE timeout > 25s
  if ($gasRaw -match 'function carregarInicio_\([\s\S]{0,700}const bust = String\(\(p && p\._t\)') {
    Add-Check "guard.i122.inicio.cache" "fail" "carregarInicio_ ainda bustar cache por _t (I122)"
  } elseif ($gasRaw -notmatch 'inicio_v4_') {
    Add-Check "guard.i122.inicio.cache" "fail" "inicio_v4_ ausente (I122)"
  } else {
    Add-Check "guard.i122.inicio.cache" "ok" "carregarInicio cache ignora _t"
  }
  $syncPath = Join-Path $root "mk-sync.js"
  if (Test-Path $syncPath) {
    $syncRaw = Get-Content -Path $syncPath -Raw -Encoding UTF8
    if ($syncRaw -notmatch 'MK_INICIO_API_TIMEOUT_MS') {
      Add-Check "guard.i122.fe.timeout" "fail" "MK_INICIO_API_TIMEOUT_MS ausente (I122)"
    } elseif ($syncRaw -notmatch 'mkInicioCacheFresh_') {
      Add-Check "guard.i122.fe.timeout" "fail" "mkInicioCacheFresh_ ausente (I122)"
    } else {
      Add-Check "guard.i122.fe.timeout" "ok" "sync timeout 55s + sem cache fantasma"
    }
  }

  # I125 — salvar/▶ sem scan full-sheet; invalidate loc sem dash
  if ($gasRaw -notmatch 'LOOKBACK = 120') {
    Add-Check "guard.i125.conta.mestre" "fail" "findContaMestre LOOKBACK 120 ausente (I125/I125c)"
  } elseif ($gasRaw -notmatch 'IDs monotônicos|lastId \+ 1|loc_next_id_v1') {
    Add-Check "guard.i125.nextId" "fail" "nextId_ O\(1\)/cache ausente (I125)"
  } elseif ($gasRaw -match 'function invalidateInicioResumoCache_\([\s\S]{0,900}invalidateDashCaches_\(\);\s*\r?\n\s*\} catch') {
    Add-Check "guard.i125.invalidate.dash" "fail" "invalidateInicio ainda chama dash sempre (I125)"
  } elseif ($gasRaw -notmatch 'includeDash') {
    Add-Check "guard.i125.invalidate.dash" "fail" "includeDash ausente em invalidateInicio (I125)"
  } else {
    Add-Check "guard.i125.salvar.iniciar" "ok" "nextId O(1)+conta dia+invalidate sem dash"

  if ($gasRaw -notmatch '_ssCache_') {
    Add-Check "guard.i125c.ss.cache" "fail" "ss_() sem cache de request (I125c)"
  } elseif ($gasRaw -notmatch 'removeAll') {
    Add-Check "guard.i125c.invalidate" "fail" "invalidateInicio sem removeAll (I125c)"
  } elseif ($gasRaw -notmatch 'LOOKBACK = 120') {
    Add-Check "guard.i125c.lookback" "fail" "LOOKBACK 120 ausente (I125c)"
  } else {
    Add-Check "guard.i125c.ss.cache" "ok" "ss_ cache + invalidate leve + lookback 120"
  }

  if ($gasRaw -notmatch '_locLastRow_|locLastRow_') {
    Add-Check "guard.i125d.lastRow" "fail" "locLastRow_ ausente (I125d)"
  } elseif ($gasRaw -notmatch 'loc_next_id_v1') {
    Add-Check "guard.i125d.nextId.cache" "fail" "nextId ScriptCache ausente (I125d)"
  } elseif ($gasRaw -notmatch 'function iniciarTimer_[\s\S]{0,2500}getRange\(rowIndex, 3, 1, 23\)') {
    Add-Check "guard.i125d.iniciar.batch" "fail" "iniciarTimer sem batch C→Y (I125d)"
  } elseif ($gasRaw -notmatch 'function salvarLocacao_[\s\S]{0,3500}getRange\(newRow, 1, 1, 25\)') {
    Add-Check "guard.i125d.salvar.batch" "fail" "salvarLocacao sem setValues\(25\) (I125d)"
  } else {
    Add-Check "guard.i125d.batch" "ok" "lastRow 1x + nextId cache + salvar/▶ batch write"
  }

  }
  $novaPath = Join-Path $root "mk-nova.js"
  $opPath = Join-Path $root "mk-operacao.js"
  if ((Test-Path $novaPath) -and (Test-Path $opPath)) {
    $novaRaw = Get-Content -Path $novaPath -Raw -Encoding UTF8
    $opRaw = Get-Content -Path $opPath -Raw -Encoding UTF8
    if ($novaRaw -match 'novaPosSaveSync_[\s\S]{0,400}syncController\(true') {
      Add-Check "guard.i125.fe.sync" "fail" "novaPosSaveSync_ usa force=true (I125)"
    } elseif ($opRaw -match 'function iniciarContagem[\s\S]{0,8000}broadcastInvalidate\(\);\s*\r?\n\s*syncController\(true') {
      Add-Check "guard.i125.fe.sync" "fail" "iniciarContagem force=true pos-▶ (I125)"
    } elseif ($opRaw -match 'function iniciarContagem[\s\S]{0,8000}broadcastInvalidate\(\);\s*\r?\n\s*//[^\n]*\r?\n\s*syncController\(false') {
      Add-Check "guard.i125.fe.sync" "ok" "iniciarContagem sync suave sem force"
    } elseif ($opRaw -match 'function iniciarContagem[\s\S]{0,8000}syncController\(false') {
      Add-Check "guard.i125.fe.sync" "ok" "iniciarContagem sync suave sem force"
    } else {
      Add-Check "guard.i125.fe.sync" "fail" "iniciarContagem force=true pos-▶ (I125)"
    }
    if ($opRaw -match 'Início não confirmado[\s\S]{0,250}syncController\(true') {
      Add-Check "guard.i143.iniciar.noForce" "fail" "iniciarContagem catch ainda usa force=1 (I143)"
    } elseif ($opRaw -notmatch 'isTimeout' -or $opRaw -notmatch '28000') {
      Add-Check "guard.i143.iniciar.timeout" "fail" "iniciarContagem sem keep-optimistic em timeout 28s (I143)"
    } elseif ($novaRaw -notmatch 'NOVA_SAVE_DEDUP_MS' -or $novaRaw -notmatch 'NÃO salve de novo') {
      Add-Check "guard.i143.salvar.dedup" "fail" "anti-duplicata FE ausente (I143)"
    } else {
      Add-Check "guard.i143.fe" "ok" "▶ timeout keep + salvar dedup 90s"
    }
  }

  $syncPath = Join-Path $root "mk-sync.js"
  if (Test-Path $syncPath) {
    $syncRaw = Get-Content -Path $syncPath -Raw -Encoding UTF8
    if ($syncRaw -match 'hiddenMs > 30000\) syncController\(true') {
      Add-Check "guard.i145.visibility.noForce" "fail" "visibility>30s ainda force=1 (I145)"
    } elseif ($syncRaw -match 'idleMs > _IDLE_MS[\s\S]{0,280}syncController\(true') {
      Add-Check "guard.i145.idle.noForce" "fail" "idle 5min ainda force=1 (I145)"
    } else {
      Add-Check "guard.i145.sync.warm" "ok" "idle/visibility sync warm sem force=1"
    }
    # I151 — encerrar fantasma: listarAtivas autoridade + reconcile + cache
    if ($syncRaw -notmatch 'mkReconcileFantasmasEmergencia_') {
      Add-Check "guard.i151.reconcile" "fail" "mkReconcileFantasmasEmergencia_ ausente (I151b)"
    } elseif ($syncRaw -notmatch 'mkScheduleFantasmaReconcile_') {
      Add-Check "guard.i151.reconcile" "fail" "reconcile pos carregarInicio ausente (I151b)"
    } else {
      Add-Check "guard.i151.reconcile" "ok" "reconcile listarAtivas pos inicio"
    }
    if ($syncRaw -notmatch 'payload\.ativos\.length === 0[\s\S]{0,160}mkInvalidateInicioCache_') {
      Add-Check "guard.i151.listar.invalidate" "fail" "listarAtivas=0 nao invalida cache (I151b)"
    } else {
      Add-Check "guard.i151.listar.invalidate" "ok" "listarAtivas vazio limpa mk_inicio_cache"
    }
    if ($syncRaw -notmatch 'fromListar[\s\S]{0,220}return false') {
      Add-Check "guard.i151.orphans" "fail" "orphans 120s com fonte listarAtivas (I151b)"
    } else {
      Add-Check "guard.i151.orphans" "ok" "listarAtivas sem grace 120s"
    }
    if ($syncRaw -notmatch 'mkSyncListarAtivasFallback_') {
      Add-Check "guard.i151.fallback" "fail" "mkSyncListarAtivasFallback_ ausente (I148)"
    } else {
      Add-Check "guard.i151.fallback" "ok" "fallback listarAtivas operacional"
    }
  }

  $drawerPath = Join-Path $root "mk-drawer.js"
  if (Test-Path $drawerPath) {
    $drawerRaw = Get-Content -Path $drawerPath -Raw -Encoding UTF8
    if ($drawerRaw -notmatch 'function mkEncerrarPurgeLocal_') {
      Add-Check "guard.i151.purge" "fail" "mkEncerrarPurgeLocal_ ausente (I148)"
    } elseif ($drawerRaw -notmatch 'mkEncerrarPurgeLocal_[\s\S]{0,400}mkInvalidateInicioCache_') {
      Add-Check "guard.i151.purge" "fail" "purge encerrar sem invalidate cache (I151)"
    } else {
      Add-Check "guard.i151.purge" "ok" "purge encerrar + invalidate cache"
    }
    # Casa o padrão no SOURCE (regex JS), não o texto já expandido
    if ($drawerRaw -notmatch 'j\[aá\]\\s\+finalizada|locacao\\s\+ja\\s\+finalizada') {
      Add-Check "guard.i151.purge.409" "fail" "regex 409 encerrada estreita (I148/I151)"
    } else {
      Add-Check "guard.i151.purge.409" "ok" "409 encerrada/finalizada remove card"
    }
  } else {
    Add-Check "guard.i151.purge" "fail" "mk-drawer.js ausente"
  }

  $snapPath = Join-Path $root "mk-local-snapshot.js"
  if (Test-Path $snapPath) {
    $snapRaw = Get-Content -Path $snapPath -Raw -Encoding UTF8
    if ($snapRaw -notmatch 'parcial && ativos\.length > 0\) return') {
      Add-Check "guard.i151.snapshot" "fail" "snapshot parcial vazio nao limpa fantasma (I151)"
    } else {
      Add-Check "guard.i151.snapshot" "ok" "snapshot vazio grava no IDB/LS"
    }
  } else {
    Add-Check "guard.i151.snapshot" "fail" "mk-local-snapshot.js ausente"
  }

  $corePath = Join-Path $root "mk-core.js"
  if (Test-Path $corePath) {
    $coreRaw = Get-Content -Path $corePath -Raw -Encoding UTF8
    if ($coreRaw -notmatch 'mkReconcileFantasmasEmergencia_') {
      Add-Check "guard.i151.boot" "fail" "boot sem reconcile 2s (I151b)"
    } else {
      Add-Check "guard.i151.boot" "ok" "boot reconcile cedo"
    }
  }

  if ($gasRaw -notmatch 'function veiculoJaAberto_') {
    Add-Check "guard.i143.gas.veiculo" "fail" "veiculoJaAberto_ ausente (I143)"
  } else {
    Add-Check "guard.i143.gas.veiculo" "ok" "GAS bloqueia veiculo ja aberto"
  }

  # I153 — anular Encerrada duplicata + trava encerrar <90s
  if ($gasRaw -notmatch 'function anularLocacaoEncerradaAdmin_') {
    Add-Check "guard.i153.anular" "fail" "anularLocacaoEncerradaAdmin_ ausente (I153)"
  } elseif ($gasRaw -notmatch "case 'anularLocacaoEncerradaAdmin'") {
    Add-Check "guard.i153.anular" "fail" "case anularLocacaoEncerradaAdmin ausente (I153)"
  } else {
    Add-Check "guard.i153.anular" "ok" "API anular Encerrada duplicata"
  }
  if ($gasRaw -notmatch 'encerrarCurto' -or $gasRaw -notmatch 'confirmarCurto') {
    Add-Check "guard.i153.encerrar.curto" "fail" "trava encerrar <90s ausente (I153)"
  } else {
    Add-Check "guard.i153.encerrar.curto" "ok" "encerrar <90s exige confirmarCurto"
  }
  $drawerPathI153 = Join-Path $root "mk-drawer.js"
  if (Test-Path $drawerPathI153) {
    $drawerI153 = Get-Content -Path $drawerPathI153 -Raw -Encoding UTF8
    if ($drawerI153 -notmatch 'confirmarCurto' -or $drawerI153 -notmatch 'encerrarCurto') {
      Add-Check "guard.i153.fe.curto" "fail" "FE sem confirm encerrarCurto (I153)"
    } else {
      Add-Check "guard.i153.fe.curto" "ok" "drawer confirma encerrar curto"
    }
  }

  # I154 — GAS HTML 404 / rede → fila offline; auditoria sort cronológico
  if ($gasRaw -notmatch 'function auditTsSortKey_') {
    Add-Check "guard.i154.audit.sort" "fail" "auditTsSortKey_ ausente (I154)"
  } else {
    Add-Check "guard.i154.audit.sort" "ok" "auditoria sort por data/hora"
  }
  $apiPathI154 = Join-Path $root "mk-api.js"
  $offPathI154 = Join-Path $root "mk-offline-queue.js"
  if ((Test-Path $apiPathI154) -and (Test-Path $offPathI154)) {
    $apiRawI154 = Get-Content -Path $apiPathI154 -Raw -Encoding UTF8
    $offRawI154 = Get-Content -Path $offPathI154 -Raw -Encoding UTF8
    if ($apiRawI154 -notmatch 'gas-unstable' -or $offRawI154 -notmatch 'gas-unstable') {
      Add-Check "guard.i154.fe.gas404" "fail" "FE sem fila em GAS HTML 404 (I154)"
    } else {
      Add-Check "guard.i154.fe.gas404" "ok" "404/HTML GAS enfileira salvar"
    }
    if ($apiRawI154 -notmatch 'isUnstableErr_' -or $apiRawI154 -notmatch 'I154b') {
      Add-Check "guard.i154.fe.retry" "fail" "FE sem retry 404/5xx (I154b)"
    } else {
      Add-Check "guard.i154.fe.retry" "ok" "api retry 1x em GAS instavel"
    }
    # I187 — short-circuit offline + fila encerrar/cancelar + orphans fila
    if ($apiRawI154 -notmatch 'offline-navigator' -or $apiRawI154 -notmatch '_mkOfflineFlushing') {
      Add-Check "guard.i187.api.shortcircuit" "fail" "api() sem short-circuit offline (I187)"
    } else {
      Add-Check "guard.i187.api.shortcircuit" "ok" "api short-circuit sem rede"
    }
    if ($offRawI154 -notmatch 'encerrarLocacao' -or $offRawI154 -notmatch 'cancelarLocacao' -or $offRawI154 -notmatch 'mkOfflineFlushOk_') {
      Add-Check "guard.i187.fila.encerrar" "fail" "fila offline sem encerrar/cancelar (I187)"
    } else {
      Add-Check "guard.i187.fila.encerrar" "ok" "fila salvar/▶/encerrar/cancelar"
    }
  }
  $syncPathI154 = Join-Path $root "mk-sync.js"
  if (Test-Path $syncPathI154) {
    $syncRawI154 = Get-Content -Path $syncPathI154 -Raw -Encoding UTF8
    if ($syncRawI154 -notmatch 'MK_LISTAR_ATIVAS_TIMEOUT_MS = 45000') {
      Add-Check "guard.i154.listar.timeout" "fail" "listarAtivas timeout <45s (I154b)"
    } else {
      Add-Check "guard.i154.listar.timeout" "ok" "listarAtivas timeout 45s"
    }
    if ($syncRawI154 -notmatch 'mkSessaoFilaOffline_' -or $syncRawI154 -notmatch 'Number\(s\.rowIndex\) < 0') {
      Add-Check "guard.i187.sync.orphans" "fail" "sync apaga orphans temp ri<0 (I187/I191)"
    } else {
      Add-Check "guard.i187.sync.orphans" "ok" "orphans temp ri<0 preservados"
    }
    # I191 — fantasma ri>0 não sobrevive a listarAtivas / boot por flag offline stale
    if ($syncRawI154 -notmatch 'I191' -or $syncRawI154 -notmatch 'mkSessaoOrphanOtimista_' -or $syncRawI154 -notmatch 'mkOfflinePruneStaleQueue_') {
      Add-Check "guard.i191.fantasma.orphans" "fail" "I191 orphans/prune ausente (fantasma João)"
    } else {
      Add-Check "guard.i191.fantasma.orphans" "ok" "listarAtivas dropa ri>0 stale"
    }
  }
  $snapPathI191 = Join-Path $root "mk-local-snapshot.js"
  if (Test-Path $snapPathI191) {
    $snapRawI191 = Get-Content -Path $snapPathI191 -Raw -Encoding UTF8
    if ($snapRawI191 -notmatch 'mkPurgeLocacoesFantasmaHard_' -or $snapRawI191 -notmatch 'mkAutoPurgeFantasmaOnVersionBump_') {
      Add-Check "guard.i191.fantasma.purge" "fail" "purge duro / auto bump ausente (I191)"
    } else {
      Add-Check "guard.i191.fantasma.purge" "ok" "purge fantasma + auto por versão"
    }
    if ($snapRawI191 -notmatch 'I191: flags _offline' -or $snapRawI191 -notmatch 'Number\(s\.rowIndex\) < 0\) return true') {
      Add-Check "guard.i191.boot.inflight" "fail" "boot inflight sem trava I191 ri<0"
    } else {
      Add-Check "guard.i191.boot.inflight" "ok" "boot inflight só ri<0 / otimista 90s"
    }
  }
  $bootPathI191 = Join-Path $root "mk-boot.js"
  if (Test-Path $bootPathI191) {
    $bootRawI191 = Get-Content -Path $bootPathI191 -Raw -Encoding UTF8
    if ($bootRawI191 -notmatch 'mkAutoPurgeFantasmaOnVersionBump_') {
      Add-Check "guard.i191.boot.autopurge" "fail" "boot sem auto-purge I191"
    } else {
      Add-Check "guard.i191.boot.autopurge" "ok" "boot chama auto-purge I191"
    }
  }
  # I192 — listarAtivas não pode apagar Encerradas (La Ville hist vazio)
  if (Test-Path $snapPathI191) {
    $snapRawI192 = Get-Content -Path $snapPathI191 -Raw -Encoding UTF8
    if ($snapRawI192 -notmatch 'I192' -or $snapRawI192 -notmatch 'encHojeData') {
      Add-Check "guard.i192.snapshot.enchoje" "fail" "snapshot parcial apaga encHoje (I192)"
    } else {
      Add-Check "guard.i192.snapshot.enchoje" "ok" "snapshot preserva encHoje em parcial"
    }
    if ($snapRawI192 -notmatch 'listarAtivas é autoridade' -and $snapRawI192 -notmatch 'I151/I191') {
      Add-Check "guard.i192.snapshot.ativos" "fail" "snapshot ainda reidrata Ativa fantasma"
    } else {
      Add-Check "guard.i192.snapshot.ativos" "ok" "boot snapshot nao reidrata Ativa ri>0"
    }
  }
  $syncPathI192 = Join-Path $root "mk-sync.js"
  if (Test-Path $syncPathI192) {
    $syncRawI192 = Get-Content -Path $syncPathI192 -Raw -Encoding UTF8
    if ($syncRawI192 -notmatch 'mkScheduleEncHojeRepair_' -or $syncRawI192 -notmatch 'mkRepairEncHojeFromInicio_') {
      Add-Check "guard.i192.enchoje.repair" "fail" "repair encHoje apos listarAtivas ausente (I192)"
    } else {
      Add-Check "guard.i192.enchoje.repair" "ok" "repair encHoje apos listarAtivas-only"
    }
  }
  # I194 — admin holding: sessoesAtivas (não só sessaoAtiva=null)
  $authPathI194 = Join-Path $root "mk-auth.js"
  if (Test-Path $authPathI194) {
    $authRawI194 = Get-Content -Path $authPathI194 -Raw -Encoding UTF8
    if ($authRawI194 -notmatch 'mkAuthPickSessaoFromApi_' -or $authRawI194 -notmatch 'sessoesAtivasRemotas' -or $authRawI194 -notmatch 'mkAuthOperadorIdsLogados_') {
      Add-Check "guard.i194.sessoes.mapa" "fail" "FE ignora sessoesAtivas no holding (I194)"
    } else {
      Add-Check "guard.i194.sessoes.mapa" "ok" "banner/admin usam sessoesAtivas"
    }
    if ($authRawI194 -notmatch 'mkAuthRefreshSessaoTurno_' -or $authRawI194 -notmatch 'mkAuthOpsListParams_\(\)') {
      Add-Check "guard.i194.refresh.unidade" "fail" "refresh turno sem unidade (sessaoAtiva null)"
    } else {
      Add-Check "guard.i194.refresh.unidade" "ok" "refresh turno com mkAuthOpsListParams_"
    }
    # I195 — boot/deslogar holding não pode usar all→golden nem liberar as duas lojas
    if ($authRawI194 -notmatch 'I195' -or $authRawI194 -notmatch 'applySessaoAposLiberar_' -or $authRawI194 -notmatch 'mkAuthUnidadeDoOperadorId_') {
      Add-Check "guard.i195.liberar.loja" "fail" "deslogar holding sem loja do operador (I195)"
    } else {
      Add-Check "guard.i195.liberar.loja" "ok" "deslogar usa loja do operador"
    }
    if ($authRawI194 -match '__mkLoginOpsPromise = apiCall\(\{ action: ''listarOperadoresLogin'' \}') {
      Add-Check "guard.i195.boot.opsparams" "fail" "boot prefetch listarOperadoresLogin sem unidade (I195)"
    } elseif ($authRawI194 -notmatch '__mkLoginOpsPromise = apiCall\(mkAuthOpsListParams_') {
      Add-Check "guard.i195.boot.opsparams" "fail" "boot prefetch sem mkAuthOpsListParams_ (I195)"
    } else {
      Add-Check "guard.i195.boot.opsparams" "ok" "boot prefetch com unidade"
    }
  }
  # I196 — auth não pode sobrescrever unidadeId explícito (custos/relatório/hist)
  $cusPathI196 = Join-Path $root "mk-custos.js"
  if (Test-Path $cusPathI196) {
    $cusRawI196 = Get-Content -Path $cusPathI196 -Raw -Encoding UTF8
    if ($cusRawI196 -match 'unidadeId:\s*custoUnidadeSel_\s*,\s*\.\.\.apiParamsComAuth_' -or
        $cusRawI196 -match "unidadeId:\s*'all'\s*,\s*\.\.\.apiParamsComAuth_") {
      Add-Check "guard.i196.custos.auth" "fail" "salvarCusto/listarCustos com auth depois do unidadeId (I196)"
    } elseif ($cusRawI196 -notmatch 'I196/I183b' -or $cusRawI196 -notmatch 'Object\.assign\(\{\}, authP') {
      Add-Check "guard.i196.custos.auth" "fail" "custos sem Object.assign auth+unidadeId (I196)"
    } else {
      Add-Check "guard.i196.custos.auth" "ok" "custos forcam unidadeId apos auth"
    }
  }
  $admPathI196 = Join-Path $root "mk-admin.js"
  if (Test-Path $admPathI196) {
    $admRawI196 = Get-Content -Path $admPathI196 -Raw -Encoding UTF8
    if ($admRawI196 -match "unidadeId:\s*'golden'\s*,\s*\.\.\.apiParamsComAuth_") {
      Add-Check "guard.i196.relatorio.auth" "fail" "relatorio kpiMes golden engolido pelo auth (I196)"
    } elseif ($admRawI196 -notmatch 'I196/I183b: Relatório Golden' -and $admRawI196 -notmatch 'I196/I183b: golden por último') {
      Add-Check "guard.i196.relatorio.auth" "fail" "relatorio sem forcar golden apos auth (I196)"
    } else {
      Add-Check "guard.i196.relatorio.auth" "ok" "relatorio Golden apos auth"
    }
    if ($admRawI196 -notmatch 'fatHojeCanonica_' -or $admRawI196 -notmatch 'I196: balcão — nunca herdar fat') {
      Add-Check "guard.i196.fat.balcao" "fail" "fatHojeCanonica_ sem trava balcão (I196)"
    } else {
      Add-Check "guard.i196.fat.balcao" "ok" "fatHoje fail-closed no balcão"
    }
  }
  $histPathI196 = Join-Path $root "mk-historico.js"
  if (Test-Path $histPathI196) {
    $histRawI196 = Get-Content -Path $histPathI196 -Raw -Encoding UTF8
    if ($histRawI196 -match 'mkIsBalcaoEstrito_.*\? uidHist : ''all''' -or $histRawI196 -match 'mkIsBalcaoEstrito_\(\)\) \? uidHist : ''all''') {
      Add-Check "guard.i196.hist.uid" "fail" "hist holding ainda forca all com pill loja (I196)"
    } elseif ($histRawI196 -notmatch 'I170/I196') {
      Add-Check "guard.i196.hist.uid" "fail" "hist sem pedido por pill (I196)"
    } else {
      Add-Check "guard.i196.hist.uid" "ok" "hist pede unidade do filtro/pill"
    }
  }
  $novaPathI187 = Join-Path $root "mk-nova.js"
  if (Test-Path $novaPathI187) {
    $novaRawI187 = Get-Content -Path $novaPathI187 -Raw -Encoding UTF8
    if ($novaRawI187 -notmatch 'rowIndexFromSalvar_' -or $novaRawI187 -notmatch 'ri < 0') {
      Add-Check "guard.i187.nova.rowtemp" "fail" "rowIndexFromSalvar_ sem temp negativo (I187)"
    } else {
      Add-Check "guard.i187.nova.rowtemp" "ok" "rowIndex temp offline preservado"
    }
  }

  # I197 — audit follow-up: Firebase sem ativos; IDB por uid; GP sessoesAtivas; fantasma map-wide
  $fbPathI197 = Join-Path $root "mk-firebase.js"
  if (Test-Path $fbPathI197) {
    $fbRawI197 = Get-Content -Path $fbPathI197 -Raw -Encoding UTF8
    if ($fbRawI197 -match 'aplicarDadosInicio\(\{[^}]*ativos') {
      Add-Check "guard.i197.firebase.ativos" "fail" "Firebase ainda aplica ativos (fantasma I197)"
    } elseif ($fbRawI197 -notmatch 'mkSyncListarAtivasFallback_') {
      Add-Check "guard.i197.firebase.ativos" "fail" "Firebase sem reconcile listarAtivas (I197)"
    } else {
      Add-Check "guard.i197.firebase.ativos" "ok" "Firebase so dispara listarAtivas"
    }
  }
  $idbPathI197 = Join-Path $root "mk-idb-store.js"
  if (Test-Path $idbPathI197) {
    $idbRawI197 = Get-Content -Path $idbPathI197 -Raw -Encoding UTF8
    if ($idbRawI197 -notmatch 'mkIdbSnapshotKey_' -or $idbRawI197 -notmatch 'snapshot_v1_') {
      Add-Check "guard.i197.idb.uid" "fail" "IDB snapshot ainda global snapshot_v1 (I197)"
    } else {
      Add-Check "guard.i197.idb.uid" "ok" "IDB snapshot por unidade"
    }
  }
  $gpPathI197 = Join-Path $root "mk-gestao-pessoas-admin.js"
  if (Test-Path $gpPathI197) {
    $gpRawI197 = Get-Content -Path $gpPathI197 -Raw -Encoding UTF8
    if ($gpRawI197 -notmatch 'gpAdmLogadosBalcaoIds_' -or $gpRawI197 -match 'logadoBalcao: sessaoId === Number') {
      Add-Check "guard.i197.gp.sessoes" "fail" "GP badges ainda so sessaoAtiva singular (I197)"
    } else {
      Add-Check "guard.i197.gp.sessoes" "ok" "GP badges via sessoesAtivas"
    }
  }
  if (Test-Path $authPathI194) {
    $authRawI197 = Get-Content -Path $authPathI194 -Raw -Encoding UTF8
    if ($authRawI197 -notmatch 'window\.applySessaoAtivaFromApi_' -or $authRawI197 -notmatch 'window\.mkAuthOperadorIdsLogados_') {
      Add-Check "guard.i197.auth.export" "fail" "applySessaoAtivaFromApi_/idsLogados nao exportados (I197)"
    } elseif ($authRawI197 -notmatch 'presente em QUALQUER loja' -and $authRawI197 -notmatch 'QUALQUER loja do mapa') {
      Add-Check "guard.i197.fantasma.map" "fail" "reconcile fantasma nao e map-wide (I197)"
    } else {
      Add-Check "guard.i197.auth.export" "ok" "exports + fantasma map-wide"
    }
  }
  $syncPathI197 = Join-Path $root "mk-sync.js"
  if (Test-Path $syncPathI197) {
    $syncRawI197 = Get-Content -Path $syncPathI197 -Raw -Encoding UTF8
    if ($syncRawI197 -match 'if \(cached\) aplicarDadosInicio\(cached\);' ) {
      Add-Check "guard.i197.cache.ativos" "fail" "sync ainda reidrata Ativa do cache frio (I197)"
    } elseif ($syncRawI197 -notmatch 'ativos: \[\]' -or $syncRawI197 -notmatch '_syncGeneration') {
      Add-Check "guard.i197.cache.ativos" "fail" "sync sem strip ativos / generation (I197)"
    } else {
      Add-Check "guard.i197.cache.ativos" "ok" "cache frio sem Ativa + gen stale"
    }
    if ($syncRawI197 -notmatch 'mkInicioCacheSafeForApply_') {
      Add-Check "guard.i198.cache.policy" "fail" "sync sem politica unica mkInicioCacheSafeForApply_ (I198)"
    } else {
      Add-Check "guard.i198.cache.policy" "ok" "politica cache-safe I198"
    }
  }

  # I199 — folha: competência do voo + match mês (Outubro não herda Novembro)
  $gpAdmPathI199 = Join-Path $root "mk-gestao-pessoas-admin.js"
  if (Test-Path $gpAdmPathI199) {
    $gpAdmRawI199 = Get-Content -Path $gpAdmPathI199 -Raw -Encoding UTF8
    if ($gpAdmRawI199 -notmatch 'gpAdmPanelCompInFlight_' -or $gpAdmRawI199 -notmatch 'gpAdmHasFolhaForComp_' -or $gpAdmRawI199 -notmatch 'switchComp') {
      Add-Check "guard.i199.folha.comp" "fail" "folha sem trava competencia/switchComp (I199)"
    } elseif ($gpAdmRawI199 -notmatch '180000') {
      Add-Check "guard.i199.folha.comp" "fail" "folha sem timeout 180s (I199)"
    } else {
      Add-Check "guard.i199.folha.comp" "ok" "folha match competencia + cancel switch"
    }
    # I200 — paint/render NUNCA dispara ensureFull (loop Carregando eterno pós-I199)
    $folhaFn = [regex]::Match($gpAdmRawI199, 'function gpAdmRenderFolha_\(\)\s*\{[\s\S]*?\n  function ').Value
    if (-not $folhaFn) {
      Add-Check "guard.i200.folha.paint" "fail" "gpAdmRenderFolha_ nao encontrado (I200)"
    } elseif ($folhaFn -match 'gpAdmEnsureFullPanel_|mkGpAdmLoad_\(') {
      Add-Check "guard.i200.folha.paint" "fail" "renderFolha dispara rede/ensureFull — loop Carregando (I200)"
    } elseif ($gpAdmRawI199 -notmatch 'gpAdmArmFolhaWatchdog_') {
      Add-Check "guard.i200.folha.paint" "fail" "folha sem watchdog I200"
    } else {
      Add-Check "guard.i200.folha.paint" "ok" "renderFolha so pinta; load so por tab/comp/retry"
    }
  }

  # I198 — audit família dual-loja (ir além dos guards pontuais)
  $familiaAudit = Join-Path $root "scripts\audit-familia-dual-loja.ps1"
  if (Test-Path $familiaAudit) {
    try {
      $famOut = & pwsh -NoProfile -File $familiaAudit -Root $root 2>&1 | Out-String
      if ($LASTEXITCODE -ne 0) {
        Add-Check "guard.i198.familia" "fail" ("anti-padrao familia: " + ($famOut.Trim().Substring(0, [Math]::Min(180, $famOut.Trim().Length))))
      } else {
        Add-Check "guard.i198.familia" "ok" "audit-familia dual-loja limpo"
      }
    } catch {
      Add-Check "guard.i198.familia" "fail" ("audit-familia erro: " + $_.Exception.Message)
    }
  } else {
    Add-Check "guard.i198.familia" "fail" "scripts/audit-familia-dual-loja.ps1 ausente (I198)"
  }

  # I188/I189 — encerrar EXTRA: pagamento no card + 1 toque se pronto
  $encExtraPath = Join-Path $root "mk-enc-extra.js"
  $drawerPathI189 = Join-Path $root "mk-drawer.js"
  $homePathI189 = Join-Path $root "mk-home.js"
  if (Test-Path $encExtraPath) {
    $encExtraRaw = Get-Content -Path $encExtraPath -Raw -Encoding UTF8
    if ($encExtraRaw -notmatch 'mkEncExtraPickPagForRow_' -or $encExtraRaw -notmatch 'sc-extra-pag-grid') {
      Add-Check "guard.i188.card.pag" "fail" "card EXTRA sem botoes de pagamento (I188)"
    } else {
      Add-Check "guard.i188.card.pag" "ok" "pagamento extra no card"
    }
    if ($encExtraRaw -notmatch 'mkEncExtraStartCancelForRow_' -or $encExtraRaw -notmatch 'Nao cobrar extras|Não cobrar extras') {
      Add-Check "guard.i190.card.nocobrar" "fail" "card EXTRA sem Não cobrar (I190)"
    } else {
      Add-Check "guard.i190.card.nocobrar" "ok" "Não cobrar extras no card"
    }
    # I190: autofill do plano deve estar desligado (return false)
    if ($encExtraRaw -match 'function mkEncExtraAutofillSamePag_' -and $encExtraRaw -notmatch 'function mkEncExtraAutofillSamePag_[\s\S]{0,200}return false') {
      Add-Check "guard.i190.no-autofill" "fail" "autofill plano→extra ainda ativo (I190)"
    } else {
      Add-Check "guard.i190.no-autofill" "ok" "extra nao herda plano sozinho"
    }
  }
  if ((Test-Path $drawerPathI189) -and (Test-Path $homePathI189)) {
    $drawerI189 = Get-Content -Path $drawerPathI189 -Raw -Encoding UTF8
    $homeI189 = Get-Content -Path $homePathI189 -Raw -Encoding UTF8
    if ($drawerI189 -match 'mkEncExtraAutofillSamePag_\(s\)') {
      Add-Check "guard.i190.pedir.noautofill" "fail" "pedirEncerrar/abrirDrawer ainda chama autofill (I190)"
    } else {
      Add-Check "guard.i190.pedir.noautofill" "ok" "Encerrar sem autofill do plano"
    }
    if ($drawerI189 -notmatch 'function pedirEncerrar' -or $drawerI189 -notmatch 'confirmarEncerrar\(\)') {
      Add-Check "guard.i189.pedir.direto" "fail" "pedirEncerrar nao desliga direto quando pronto (I189)"
    } else {
      Add-Check "guard.i189.pedir.direto" "ok" "Encerrar 1 toque se escolha explicita OK"
    }
    if ($homeI189 -notmatch 'pedirEncerrar\(') {
      Add-Check "guard.i189.home.btn" "fail" "card Encerrar nao chama pedirEncerrar (I189)"
    } else {
      Add-Check "guard.i189.home.btn" "ok" "card Encerrar → pedirEncerrar"
    }
  }

  # I155 — lookback listarAtivas/carregarInicio (anti full-sheet 404)
  if ($gasRaw -notmatch 'function locSheetTail_') {
    Add-Check "guard.i155.locSheetTail" "fail" "locSheetTail_ ausente (I155)"
  } else {
    Add-Check "guard.i155.locSheetTail" "ok" "locSheetTail_ cauda LOCAÇÕES"
  }
  if ($gasRaw -notmatch 'COL_LOC_LOOKBACK_\s*=\s*600') {
    Add-Check "guard.i155.lookback" "fail" "COL_LOC_LOOKBACK_=600 ausente (I155)"
  } else {
    Add-Check "guard.i155.lookback" "ok" "lookback 600 LOCAÇÕES"
  }
  if ($gasRaw -notmatch "CACHE_LISTAR_ATIVAS_KEY_\s*=\s*'listar_ativas_v2'") {
    Add-Check "guard.i155.cache.ativas" "fail" "cache listarAtivas ausente (I155)"
  } else {
    Add-Check "guard.i155.cache.ativas" "ok" "cache curto listarAtivas"
  }
  if ($gasRaw -notmatch 'invalidateInicioResumoCache_' -or $gasRaw -notmatch 'CACHE_LISTAR_ATIVAS_KEY_') {
    Add-Check "guard.i155.invalidate" "fail" "invalidate sem listarAtivas cache (I155)"
  } else {
    Add-Check "guard.i155.invalidate" "ok" "escritas invalidam listarAtivas"
  }
  if ($gasRaw -match 'function carregarInicio_' ) {
    $ciSlice = if ($gasRaw -match '(?s)function carregarInicio_\(p\) \{.{0,4500}') { $Matches[0] } else { '' }
    if ($ciSlice -notmatch 'locSheetTail_') {
      Add-Check "guard.i155.inicio.tail" "fail" "carregarInicio sem locSheetTail_ (I155)"
    } else {
      Add-Check "guard.i155.inicio.tail" "ok" "carregarInicio usa cauda"
    }
  }

  # I156 — ritmo 3d lê chaves padded "01"
  if ($gasRaw -notmatch 'function fatMapDiaVal_') {
    Add-Check "guard.i156.fatMapDiaVal" "fail" "fatMapDiaVal_ ausente (I156 ritmo)"
  } else {
    Add-Check "guard.i156.fatMapDiaVal" "ok" "fatMapDiaVal_ chaves 1/01"
  }
  if ($gasRaw -notmatch 'function lastNBillingDaysFromFatMap_[\s\S]{0,800}fatMapDiaVal_') {
    Add-Check "guard.i156.ritmo.lookup" "fail" "lastNBillingDays sem fatMapDiaVal_ (I156)"
  } else {
    Add-Check "guard.i156.ritmo.lookup" "ok" "ritmo 3d usa fatMapDiaVal_"
  }
  $admPathI156 = Join-Path $root "mk-admin.js"
  if (Test-Path $admPathI156) {
    $admRawI156 = Get-Content -Path $admPathI156 -Raw -Encoding UTF8
    if ($admRawI156 -notmatch 'mkRitmoClientFallbackDiaria_') {
      Add-Check "guard.i156.fe.fallback" "fail" "FE sem fallback ritmo (I156)"
    } else {
      Add-Check "guard.i156.fe.fallback" "ok" "FE fallback ritmo se GAS 0"
    }
  }

  $authPath = Join-Path $root "mk-auth.js"
  if (Test-Path $authPath) {
    $authRaw = Get-Content -Path $authPath -Raw -Encoding UTF8
    if ($authRaw -notmatch 'mkHasLocacaoAbertaNoTablet_') {
      Add-Check "guard.idle.locacao" "fail" "mkHasLocacaoAbertaNoTablet_ ausente (I18)"
    } else {
      Add-Check "guard.idle.locacao" "ok" "idle bloqueado com locacao aberta"
    }
    if ($authRaw -notmatch 'mkAuthReconcileSessaoFantasma_') {
      Add-Check "guard.auth.fantasma" "fail" "mkAuthReconcileSessaoFantasma_ ausente (PWA sessao fantasma)"
    } else {
      Add-Check "guard.auth.fantasma" "ok" "reconcile sessao tablet x servidor"
    }
    if ($authRaw -notmatch 'mkAuthIdleRemainingMs_') {
      Add-Check "guard.idle.wallclock" "fail" "mkAuthIdleRemainingMs_ ausente (idle relogio real)"
    } else {
      Add-Check "guard.idle.wallclock" "ok" "idle admin+operador por timestamp"
    }
    if ($authRaw -notmatch 'mkAuthReleaseBalcaoServer_') {
      Add-Check "guard.idle.gas.release" "fail" "mkAuthReleaseBalcaoServer_ ausente"
    } else {
      Add-Check "guard.idle.gas.release" "ok" "logout libera balcao no GAS"
    }
    if ($authRaw -match 'function mkAuthEnsureAdminPin_[\s\S]{0,800}prompt\s*\(') {
      Add-Check "guard.auth.no-prompt-pin" "fail" "mkAuthEnsureAdminPin_ usa prompt() (I28 tablet/PWA)"
    } elseif ($authRaw -notmatch 'mkAuthEnsureAdminPin_') {
      Add-Check "guard.auth.no-prompt-pin" "fail" "mkAuthEnsureAdminPin_ ausente"
    } else {
      Add-Check "guard.auth.no-prompt-pin" "ok" "PIN admin sem prompt() no tablet"
    }
    if ($authRaw -notmatch 'mkAuthRestoreAdminPin_') {
      Add-Check "guard.auth.pin-persist" "fail" "mkAuthRestoreAdminPin_ ausente (I28 PWA perde PIN)"
    } elseif ($authRaw -notmatch 'ADMIN_PIN_PERSIST_KEY|mk_admin_pin_persist_v1') {
      Add-Check "guard.auth.pin-persist" "fail" "PIN admin sem persist 24h (I28)"
    } else {
      Add-Check "guard.auth.pin-persist" "ok" "PIN admin restaura apos PWA"
    }
    if ($authRaw -notmatch 'mkOpDeslogarBalcao[\s\S]{0,1200}liberarSessaoOperador[\s\S]{0,600}mkAuthEnsureAdminPin_') {
      Add-Check "guard.auth.deslogar-api-first" "fail" "mkOpDeslogarBalcao ordem API/PIN errada (I28)"
    } else {
      Add-Check "guard.auth.deslogar-api-first" "ok" "deslogar tenta liberar antes do PIN"
    }
    if ($authRaw -notmatch 'mkAuthLiberarSessaoOperadorAdmin_') {
      Add-Check "guard.auth.liberar-admin" "fail" "mkAuthLiberarSessaoOperadorAdmin_ ausente (I28)"
    } else {
      Add-Check "guard.auth.liberar-admin" "ok" "liberar sessao via pagina Operadores"
    }
  } else {
    Add-Check "guard.idle.locacao" "fail" "mk-auth.js ausente"
    Add-Check "guard.auth.fantasma" "fail" "mk-auth.js ausente"
  }

  $indexAuth = Join-Path $root "index.html"
  if (Test-Path $indexAuth) {
    $indexAuthRaw = Get-Content -Path $indexAuth -Raw -Encoding UTF8
    if ($indexAuthRaw -notmatch 'id="hd-turno-chip"') {
      Add-Check "guard.turno.chip" "fail" "hd-turno-chip ausente (I19)"
    } else {
      Add-Check "guard.turno.chip" "ok" "chip turno no header mobile"
    }
    if ($indexAuthRaw -notmatch 'id="mk-ops-sessao-banner"' -or $indexAuthRaw -notmatch 'mk-liberar-sessao-btn') {
      Add-Check "guard.auth.liberar-admin" "fail" "pagina Operadores sem liberar sessao (I28)"
    } else {
      Add-Check "guard.auth.liberar-admin" "ok" "Operadores: banner + liberar sessao"
    }
    $adminPath = Join-Path $root "mk-admin.js"
    if (Test-Path $adminPath) {
      $adminRaw = Get-Content -Path $adminPath -Raw -Encoding UTF8
      if ($adminRaw -notmatch 'mkAdminPinModalAsk_') {
        Add-Check "guard.auth.pin-modal" "fail" "mkAdminPinModalAsk_ ausente (I28 tablet)"
      } else {
        Add-Check "guard.auth.pin-modal" "ok" "PIN admin via modal numerico"
      }
    } else {
      Add-Check "guard.auth.pin-modal" "fail" "mk-admin.js ausente"
    }
    $relPath = Join-Path $root "mk-relacionamento.js"
    $relRaw = if (Test-Path $relPath) { Get-Content -Path $relPath -Raw -Encoding UTF8 } else { "" }
    $relK3Src = $indexAuthRaw + $relRaw
    if ($relK3Src -notmatch 'rel-badge' -or $relK3Src -notmatch 'cadastroCanonico') {
      Add-Check "guard.k3.rel-badge" "fail" "badge Cadastro ausente em Relacionamento (K.3)"
    } else {
      Add-Check "guard.k3.rel-badge" "ok" "card CRM com cadastroCanonico"
    }
  } else {
    Add-Check "guard.turno.chip" "fail" "index.html ausente"
  }

  $b6Fail = $false
  $b6Detail = @()
  foreach ($f in @('mk-admin.js', 'mk-auth.js', 'mk-core.js')) {
    $fp = Join-Path $root $f
    if (-not (Test-Path $fp)) { continue }
    $rawB6 = Get-Content -Path $fp -Raw -Encoding UTF8
    if ($rawB6 -match "ADMIN_PIN\s*=\s*['\`"]1416['\`"]" -or $rawB6 -match "adminPin:\s*['\`"]1416['\`"]") {
      $b6Fail = $true
      $b6Detail += $f
    }
  }
  $authB6 = Join-Path $root 'mk-auth.js'
  if (Test-Path $authB6) {
    $authB6Raw = Get-Content -Path $authB6 -Raw -Encoding UTF8
    if ($authB6Raw -notmatch 'mkAuthStoreAdminPin_') {
      $b6Fail = $true
      $b6Detail += 'mkAuthStoreAdminPin_ ausente'
    }
  }
  if ($b6Fail) {
    Add-Check "guard.b6.pin-gas" "fail" ($b6Detail -join ', ')
  } else {
    Add-Check "guard.b6.pin-gas" "ok" "sem PIN 1416 hardcoded no FE"
  }

  $operCheck = Join-Path $root "scripts\check-operacao-livre.ps1"
  $feCriticoNames = @("index.html", "mk-home.js", "mk-sync.js", "mk-sessao.js", "mk-core.js")
  $feAlterado = $false
  try {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $porcelain = git -C $root status --porcelain -- @feCriticoNames 2>$null
    $ErrorActionPreference = $prevEap
    if ($porcelain -and ($porcelain.Trim().Length -gt 0)) {
      $feAlterado = $true
    }
  } catch {
    Add-Check "git.status-fe-critico" "fail" $_.Exception.Message
  }
  if ($feAlterado -and (Test-Path $operCheck) -and -not $SkipNetworkTests) {
    if ($ForceOperacao) { & $operCheck -Force 2>&1 | Out-Null }
    else { & $operCheck 2>&1 | Out-Null }
    if ($LASTEXITCODE -ne 0) {
      Add-Check "guard.operacao.livre" "fail" "locacoes Ativa/Pendente - Regra 14 (I22); use -Force no check so hotfix P0"
    } else {
      Add-Check "guard.operacao.livre" "ok" "sem locacoes abertas"
    }
  } elseif ($feAlterado) {
    Add-Check "guard.operacao.livre" "skip" "SkipNetworkTests ou script ausente"
  } else {
    Add-Check "guard.operacao.livre" "ok" "FE critico nao alterado neste push"
  }

  if (-not $SkipNetworkTests) {
    $testDir = Join-Path $root "scripts\testes"
    $paridade = Join-Path $testDir "TESTE_PARIDADE_HTTP_BROWSER_GAS.ps1"
    $portal = Join-Path $testDir "TESTE_PORTAL_READONLY.ps1"
    if (-not (Test-Path $paridade)) { throw "TESTE_PARIDADE_HTTP_BROWSER_GAS.ps1 nao encontrado" }
    if (-not (Test-Path $portal)) { throw "TESTE_PORTAL_READONLY.ps1 nao encontrado" }

    $parOut = & $paridade 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Add-Check "teste.paridade" "fail" "exit $LASTEXITCODE" }
    else { Add-Check "teste.paridade" "ok" "TESTE_PARIDADE_HTTP_BROWSER_GAS" }

    $portOut = & $portal 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Add-Check "teste.portal" "fail" "exit $LASTEXITCODE" }
    else { Add-Check "teste.portal" "ok" "TESTE_PORTAL_READONLY" }

    $cron = Join-Path $testDir "TESTE_PARIDADE_CRONOMETRO_PORTAL_BALCAO.ps1"
    if (-not (Test-Path $cron)) { throw "TESTE_PARIDADE_CRONOMETRO_PORTAL_BALCAO.ps1 nao encontrado" }
    $cronOut = & $cron 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Add-Check "teste.cronometro" "fail" "exit $LASTEXITCODE" }
    else { Add-Check "teste.cronometro" "ok" "TESTE_PARIDADE_CRONOMETRO_PORTAL_BALCAO" }

    $i43 = Join-Path $testDir "TESTE_I43_CARREGAR_INICIO_READONLY.ps1"
    if (-not (Test-Path $i43)) { throw "TESTE_I43_CARREGAR_INICIO_READONLY.ps1 nao encontrado" }
    $i43Out = & $i43 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Add-Check "teste.i43" "fail" "exit $LASTEXITCODE" }
    else { Add-Check "teste.i43" "ok" "TESTE_I43_CARREGAR_INICIO_READONLY" }

    $i120 = Join-Path $testDir "TESTE_I120_ADMIN_PERF_READONLY.ps1"
    if (-not (Test-Path $i120)) { throw "TESTE_I120_ADMIN_PERF_READONLY.ps1 nao encontrado" }
    $i120Out = & $i120 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Add-Check "teste.i120" "fail" "exit $LASTEXITCODE" }
    else { Add-Check "teste.i120" "ok" "TESTE_I120_ADMIN_PERF_READONLY" }

    $i121 = Join-Path $testDir "TESTE_I121_DASH_SYNC_READONLY.ps1"
    if (-not (Test-Path $i121)) { throw "TESTE_I121_DASH_SYNC_READONLY.ps1 nao encontrado" }
    $i121Out = & $i121 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Add-Check "teste.i121" "fail" "exit $LASTEXITCODE" }
    else { Add-Check "teste.i121" "ok" "TESTE_I121_DASH_SYNC_READONLY" }

    $i151 = Join-Path $testDir "TESTE_I151_ENCERRAR_FANTASMA_READONLY.ps1"
    if (-not (Test-Path $i151)) { throw "TESTE_I151_ENCERRAR_FANTASMA_READONLY.ps1 nao encontrado" }
    $i151Out = & $i151 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Add-Check "teste.i151" "fail" "exit $LASTEXITCODE" }
    else { Add-Check "teste.i151" "ok" "TESTE_I151_ENCERRAR_FANTASMA_READONLY" }

    $i203 = Join-Path $testDir "TESTE_I203_GOLDEN_PARIDADE_LAVILLE_READONLY.ps1"
    if (-not (Test-Path $i203)) { throw "TESTE_I203_GOLDEN_PARIDADE_LAVILLE_READONLY.ps1 nao encontrado" }
    $i203Out = & $i203 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Add-Check "teste.i203" "fail" "exit $LASTEXITCODE" }
    else { Add-Check "teste.i203" "ok" "TESTE_I203_GOLDEN_PARIDADE_LAVILLE_READONLY" }

    $iso = Join-Path $testDir "TESTE_ISOLAMENTO_MULTIUNIDADE_READONLY.ps1"
    if (-not (Test-Path $iso)) { throw "TESTE_ISOLAMENTO_MULTIUNIDADE_READONLY.ps1 nao encontrado" }
    $isoOut = & $iso 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Add-Check "teste.isolamento" "fail" "exit $LASTEXITCODE" }
    else { Add-Check "teste.isolamento" "ok" "TESTE_ISOLAMENTO_MULTIUNIDADE_READONLY" }
  } else {
    Add-Check "teste.paridade" "skip" "SkipNetworkTests"
    Add-Check "teste.portal" "skip" "SkipNetworkTests"
    Add-Check "teste.cronometro" "skip" "SkipNetworkTests"
    Add-Check "teste.i43" "skip" "SkipNetworkTests"
    Add-Check "teste.i120" "skip" "SkipNetworkTests"
    Add-Check "teste.i121" "skip" "SkipNetworkTests"
    Add-Check "teste.i151" "skip" "SkipNetworkTests"
    Add-Check "teste.i203" "skip" "SkipNetworkTests"
    Add-Check "teste.isolamento" "skip" "SkipNetworkTests"
  }
} catch {
  $result.status = "fail"
  $result.error = $_.Exception.Message
  Add-Check "exception" "fail" $_.Exception.Message
}

$result.finishedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
$result | ConvertTo-Json -Depth 5

if ($result.status -ne "ok") {
  Write-Host ""
  Write-Host "pre-push-check FALHOU - corrija antes do push." -ForegroundColor Red
  exit 1
}

Write-Host ""
Write-Host "pre-push-check OK - pode publicar." -ForegroundColor Green
Write-Host "Apos git push: .\scripts\verify-publish-complete.ps1  (Regra 8 / I24)" -ForegroundColor Yellow
exit 0
