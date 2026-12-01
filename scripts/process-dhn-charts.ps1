<#
.SYNOPSIS
  Processa cartas DHN (.kap) individuais em tiles raster para o servidor nginx.

.DESCRIPTION
  Para cada zip na pasta de entrada:
    1. Extrai o .kap
    2. Converte para GeoTIFF EPSG:3857 via Docker GDAL
    3. Gera tiles PNG (zoom 10-16) via gdal2tiles.py
    4. Extrai bbox WGS84 via gdalinfo
    5. Gera charts-manifest.json

.EXAMPLE
  .\process-dhn-charts.ps1
  .\process-dhn-charts.ps1 -InputDir "C:\path\to\zips" -OutputDir "C:\path\to\tiles-output"
#>

param(
  [string]$InputDir  = "C:\Users\Rogério\Downloads\cartas dhn",
  [string]$OutputDir = "C:\Users\Rogério\projetos-nautica\nautica-br\scripts\nginx-tiles\tiles-output",
  [int]$ZoomMin = 10,
  [int]$ZoomMax = 16,
  [int]$Workers = 4
)

$ErrorActionPreference = "Stop"
$GDAL_IMAGE = "ghcr.io/osgeo/gdal:alpine-normal-latest"

# ── Preparação ────────────────────────────────────────────────────────────────

if (!(Test-Path $InputDir)) { throw "Pasta de entrada não encontrada: $InputDir" }

$tempDir   = Join-Path $OutputDir "_temp"
$chartsDir = Join-Path $OutputDir "charts"  # cada carta em subpasta
$manifest  = @()

New-Item -ItemType Directory -Force -Path $tempDir | Out-Null
New-Item -ItemType Directory -Force -Path $chartsDir | Out-Null

# Filtrar apenas zips que contêm .kap (ignorar Transacoes.zip, geotiff.zip etc.)
$zips = Get-ChildItem $InputDir -Filter "*.zip" | Where-Object {
  $_.Name -notmatch "Transacoes|geotiff|Geotiff"
}

Write-Host "=== Processamento DHN ===" -ForegroundColor Cyan
Write-Host "Entrada: $InputDir ($($zips.Count) zips válidos)"
Write-Host "Saída:   $OutputDir"
Write-Host "Zoom:    $ZoomMin-$ZoomMax"
Write-Host ""

$processed = 0
$erros = 0

foreach ($zip in $zips) {
  $processed++
  $chartBase = $zip.BaseName -replace '_\d+$', ''  # "1511_3" → "1511"
  $chartId   = $chartBase -replace '[^0-9]', ''      # garante só dígitos

  Write-Host "[$processed/$($zips.Count)] $zip.Name → carta $chartId" -NoNewline

  $zipTemp = Join-Path $tempDir $chartBase
  New-Item -ItemType Directory -Force -Path $zipTemp | Out-Null

  try {
    # 1. Extrair zip
    Expand-Archive -LiteralPath $zip.FullName -DestinationPath $zipTemp -Force

    # 2. Encontrar arquivo .kap
    $kapFile = Get-ChildItem $zipTemp -Filter "*.kap" -Recurse | Select-Object -First 1
    if (!$kapFile) {
      Write-Host " [SKIP: sem .kap]" -ForegroundColor Yellow
      continue
    }

    # 3. Copiar para pasta de input montável no Docker
    $dockerInput = Join-Path $tempDir "docker-input"
    New-Item -ItemType Directory -Force -Path $dockerInput | Out-Null
    Copy-Item $kapFile.FullName "$dockerInput\$chartId.kap" -Force

    # 4. Gerar tiles via Docker GDAL
    # gdal2tiles cria subpasta com nome do arquivo dentro do output dir
    # Montamos $chartsDir como /output, então tiles ficam em $chartsDir/$chartId/
    New-Item -ItemType Directory -Force -Path $chartsDir | Out-Null

    # Montar volume paths para Docker (converter para formato Windows → Docker)
    # Mount the parent dir of dockerOutput as /output
    # gdal2tiles creates subdirs inside /output/ automatically
    $mountInput  = $dockerInput -replace '\\', '/' -replace '^([A-Z]):', '/$1'
    $mountOutput = $chartsDir -replace '\\', '/' -replace '^([A-Z]):', '/$1'

    $gdalCmd = @"
gdal2tiles.py --zoom $ZoomMin-$ZoomMax --processes $Workers --xyz --tilesize 256 --resampling near /input/$chartId.kap /output/ 2>&1 &&
gdalinfo -json /input/$chartId.kap > /output/_info.json 2>/dev/null &&
cat /output/_info.json
"@

    $result = docker run --rm `
      -v "${mountInput}:/input:ro" `
      -v "${mountOutput}:/output" `
      $GDAL_IMAGE `
      sh -c $gdalCmd 2>&1

    # 5. Extrair bbox do output do gdalinfo -json
    $bbox = $null
    $jsonStr = ($result | Out-String)
    try {
      $jsonObj = $jsonStr | ConvertFrom-Json
      # Usar wgs84Extent (graus decimais) em vez de cornerCoordinates (Mercator)
      $extent = $jsonObj.wgs84Extent
      if ($extent -and $extent.coordinates) {
        $coords = $extent.coordinates[0]  # polygon ring
        $lons = $coords | ForEach-Object { $_[0] }
        $lats = $coords | ForEach-Object { $_[1] }
        $bbox = @(
          ($lons | Measure-Object -Minimum).Minimum,
          ($lats | Measure-Object -Minimum).Minimum,
          ($lons | Measure-Object -Maximum).Maximum,
          ($lats | Measure-Object -Maximum).Maximum
        )
      }
    } catch {
      # Fallback: extrair coordenadas DMS do gdalinfo texto
      $ulLine = ($result | Select-String "Upper Left").Line
      $lrLine = ($result | Select-String "Lower Right").Line
      if ($ulLine -and $lrLine) {
        # Formato: ( 43d14' 0.00"W, 22d51'59.99"S)
        $dmsRegex = '\(\s*(\d+)d(\d+)''\s*([\d.]+)"([NSEW]),\s*(\d+)d(\d+)''\s*([\d.]+)"([NSEW])\s*\)'
        $ulDms = [regex]::Match($ulLine, $dmsRegex)
        $lrDms = [regex]::Match($lrLine, $dmsRegex)
        if ($ulDms.Success -and $lrDms.Success) {
          function Parse-Dms($d, $m, $s, $dir) {
            $dec = [double]$d + [double]$m/60 + [double]$s/3600
            if ($dir -eq 'S' -or $dir -eq 'W') { $dec = -$dec }
            return $dec
          }
          $ulLon = Parse-Dms $ulDms.Groups[1].Value $ulDms.Groups[2].Value $ulDms.Groups[3].Value $ulDms.Groups[4].Value
          $ulLat = Parse-Dms $ulDms.Groups[5].Value $ulDms.Groups[6].Value $ulDms.Groups[7].Value $ulDms.Groups[8].Value
          $lrLon = Parse-Dms $lrDms.Groups[1].Value $lrDms.Groups[2].Value $lrDms.Groups[3].Value $lrDms.Groups[4].Value
          $lrLat = Parse-Dms $lrDms.Groups[5].Value $lrDms.Groups[6].Value $lrDms.Groups[7].Value $lrDms.Groups[8].Value
          $bbox = @(
            [math]::Min($ulLon, $lrLon),
            [math]::Min($ulLat, $lrLat),
            [math]::Max($ulLon, $lrLon),
            [math]::Max($ulLat, $lrLat)
          )
        }
      }
    }

    if (!$bbox -or ($bbox[0] -eq 0 -and $bbox[2] -eq 0)) {
      Write-Host " [WARN: sem bbox]" -ForegroundColor Yellow
      $bbox = @(0, 0, 0, 0)
    }

    # 6. Determinar nome da carta
    $chartName = "Chart $chartId"

    # 7. Adicionar ao manifesto
    $manifest += @{
      id       = $chartId
      name     = $chartName
      bbox     = $bbox
      minZoom  = $ZoomMin
      maxZoom  = $ZoomMax
    }

    # Contar tiles gerados
    $chartTileDir = Join-Path $chartsDir $chartId
    $tileCount = (Get-ChildItem $chartTileDir -Filter "*.png" -Recurse -ErrorAction SilentlyContinue).Count
    Write-Host " OK ($tileCount tiles, bbox: $($bbox -join ','))" -ForegroundColor Green

  } catch {
    Write-Host " ERRO: $_" -ForegroundColor Red
    $erros++
  } finally {
    # Limpar temp
    if (Test-Path $zipTemp) { Remove-Item $zipTemp -Recurse -Force -ErrorAction SilentlyContinue }
    if (Test-Path $dockerInput) { Remove-Item $dockerInput -Recurse -Force -ErrorAction SilentlyContinue }
  }
}

# ── Gerar manifesto ───────────────────────────────────────────────────────────

$manifestObj = @{
  version     = 1
  generatedAt = (Get-Date).ToString("o")
  chartCount  = $manifest.Count
  charts      = $manifest | Sort-Object { [int]$_.id }
}

$manifestPath = Join-Path $OutputDir "charts-manifest.json"
$manifestObj | ConvertTo-Json -Depth 5 | Set-Content -Path $manifestPath -Encoding UTF8

# ── Limpar pasta temporária ───────────────────────────────────────────────────

Remove-Item $tempDir -Recurse -Force -ErrorAction SilentlyContinue

# ── Resumo ────────────────────────────────────────────────────────────────────

Write-Host ""
Write-Host "=== Concluído ===" -ForegroundColor Cyan
Write-Host "Cartas processadas: $($manifest.Count)"
Write-Host "Erros:              $erros"
Write-Host "Manifesto:          $manifestPath"
Write-Host "Tiles:              $chartsDir"

$totalSize = (Get-ChildItem $chartsDir -Recurse -File | Measure-Object -Property Length -Sum).Sum
Write-Host "Tamanho total:      $([math]::Round($totalSize / 1MB, 1)) MB"
