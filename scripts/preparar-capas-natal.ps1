param([Parameter(Mandatory = $true)][string]$Fontes)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
Add-Type -AssemblyName System.Drawing
$null = [Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
$null = [Windows.Data.Pdf.PdfDocument,Windows.Data.Pdf,ContentType=WindowsRuntime]
$null = [Windows.Storage.Streams.InMemoryRandomAccessStream,Windows.Storage.Streams,ContentType=WindowsRuntime]
$generico = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
$acao = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and -not $_.IsGenericMethod -and $_.GetParameters().Count -eq 1 } | Select-Object -First 1
function Esperar($operacao, $tipo) {
  $tarefa = $generico.MakeGenericMethod($tipo).Invoke($null, @($operacao))
  $tarefa.GetAwaiter().GetResult()
}
$raiz = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$fontesRaiz = (Resolve-Path -LiteralPath $Fontes).Path
$traducao = Join-Path $fontesRaiz 'Traducoes_Natal_v1'
$entrega = Get-Content -LiteralPath (Join-Path $traducao 'producao/entrega_validada.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$portugues = @(Get-ChildItem -LiteralPath (Join-Path $fontesRaiz 'Livro_Ilustrado_Natal') -File -Filter '*.pdf' | Sort-Object @{Expression = { if ($_.BaseName -match '_v(\d+)$') { [int]$Matches[1] } else { 0 } }; Descending = $true})[0]
if (-not $portugues) { throw 'PDF portugues ausente' }
$origens = @(@{ idioma = 'pt-BR'; arquivo = $portugues.FullName; pasta = 'covers'; hash = $null })
foreach ($idioma in @('en-US', 'es')) {
  $pdf = @($entrega.arquivos | Where-Object { $_.kind -eq 'pdf' -and $_.lang -eq $idioma })
  if ($pdf.Count -ne 1) { throw "Edicao ambigua ou ausente: $idioma" }
  $codigo = if ($idioma -eq 'es') { 'es-ES' } else { $idioma }
  $origens += @{ idioma = $codigo; arquivo = (Join-Path $fontesRaiz $pdf[0].path); pasta = "$codigo/covers"; hash = $pdf[0].sha256 }
}
$manifesto = @()
foreach ($origem in $origens) {
  $hash = (Get-FileHash -LiteralPath $origem.arquivo -Algorithm SHA256).Hash.ToLowerInvariant()
  if ($origem.hash -and $hash -ne $origem.hash) { throw 'PDF diverge da entrega validada' }
  $arquivo = Esperar ([Windows.Storage.StorageFile]::GetFileFromPathAsync($origem.arquivo)) ([Windows.Storage.StorageFile])
  $documento = Esperar ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($arquivo)) ([Windows.Data.Pdf.PdfDocument])
  $pagina = $documento.GetPage(0)
  $memoria = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
  $opcoes = New-Object Windows.Data.Pdf.PdfPageRenderOptions
  $opcoes.DestinationWidth = 900
  $tarefa = $acao.Invoke($null, @($pagina.RenderToStreamAsync($memoria, $opcoes)))
  $tarefa.GetAwaiter().GetResult() | Out-Null
  $stream = [IO.WindowsRuntimeStreamExtensions]::AsStreamForRead($memoria)
  $imagem = [Drawing.Image]::FromStream($stream)
  $parametros = New-Object Drawing.Imaging.EncoderParameters(1)
  try {
    $pasta = [IO.Path]::GetFullPath((Join-Path $raiz ('public/books/' + $origem.pasta)))
    if (-not $pasta.StartsWith($raiz + [IO.Path]::DirectorySeparatorChar)) { throw 'Destino fora do projeto' }
    New-Item -ItemType Directory -Path $pasta -Force | Out-Null
    $codec = [Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object MimeType -eq 'image/jpeg'
    $parametros.Param[0] = New-Object Drawing.Imaging.EncoderParameter([Drawing.Imaging.Encoder]::Quality, [long]90)
    $imagem.Save((Join-Path $pasta 'natal.jpg'), $codec, $parametros)
  } finally {
    $parametros.Dispose(); $imagem.Dispose(); $stream.Dispose(); $memoria.Dispose(); $pagina.Dispose()
  }
  if ((Get-FileHash -LiteralPath $origem.arquivo -Algorithm SHA256).Hash.ToLowerInvariant() -ne $hash) { throw 'Original alterado' }
  $manifesto += [ordered]@{ id = 'natal'; idioma = $origem.idioma; origem = $origem.arquivo.Substring($fontesRaiz.Length + 1); sha256 = $hash; paginas = $documento.PageCount; publicadoCompleto = $false }
  Write-Output ($origem.idioma + ': capa pronta, original preservado')
}
$utf8 = New-Object Text.UTF8Encoding($false)
[IO.File]::WriteAllText((Join-Path $raiz 'scripts/traducoes/natal.json'), ($manifesto | ConvertTo-Json -Depth 5), $utf8)
