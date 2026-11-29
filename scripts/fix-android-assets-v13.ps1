param([string]$ClientDirectory='upstream')
$ErrorActionPreference = 'Stop'

# KABRA Android: recursos en almacenamiento privado del dispositivo, NO en la ruta del ensamblado.
$constantsFile=Join-Path $ClientDirectory 'Client.Main/Constants.cs'
$c=Get-Content $constantsFile -Raw
$old='DataPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "Data");'
$new='DataPath = OperatingSystem.IsAndroid() ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "KabraData") : Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "Data");'
if (!$c.Contains($old)) { throw 'No se encontro el directorio de datos original' }
$c=$c.Replace($old,$new)
$old=[regex]::Match($c,'public static string DataPathUrl = "https?://[^"]+/Data\.zip";').Value
if ([string]::IsNullOrWhiteSpace($old)) { throw 'No se encontro la URL local del motor' }
if (!$c.Contains($old)) { throw 'No se encontro la URL local del motor' }
$url=[string]$env:KABRA_ASSETS_ZIP_URL
if (![string]::IsNullOrWhiteSpace($url)) {
  $uri=$null
  if (![Uri]::TryCreate($url,[UriKind]::Absolute,[ref]$uri) -or $uri.Scheme -ne 'https') {
    throw 'KABRA_ASSETS_ZIP_URL debe apuntar a un ZIP directo por HTTPS'
  }
  if ($url.Contains('"') -or $url.Contains('\')) { throw 'URL ZIP invalida' }
} else { $url='' }
$c=$c.Replace($old,'public static string DataPathUrl = "' + $url + '";')
Set-Content $constantsFile -Value $c -Encoding utf8

$loadFile=Join-Path $ClientDirectory 'Client.Main/Scenes/LoadScene.cs'
$s=Get-Content $loadFile -Raw
if (!$s.Contains('//    _dataPathUrl,')) { throw 'No se encontro selector de URL' }
$s=$s.Replace('//    _dataPathUrl,','_dataPathUrl,')
# Si se publica un paquete de KABRA, usar SOLO ese paquete; no mezclar con otro juego.
$urls='string[] urls = {'+[char]10+'            //    _dataPathUrl,'+[char]10+'                Constants.DefaultDataPathUrl'+[char]10+'            };'
# Reemplazar el bloque a partir de sus marcadores para ignorar finales CRLF.
$start=$s.IndexOf('            string[] urls = {',[StringComparison]::Ordinal)
$end=if($start -ge 0){$s.IndexOf('            Exception lastError = null;',$start,[StringComparison]::Ordinal)}else{-1}
if($start -lt 0 -or $end -le $start){throw 'No se encontro lista de orígenes de descarga'}
$sourceChoice=@'
            string[] urls = string.IsNullOrWhiteSpace(_dataPathUrl)
                ? new[] { Constants.DefaultDataPathUrl }
                : new[] { _dataPathUrl };
'@
$s=$s.Substring(0,$start)+$sourceChoice+[Environment]::NewLine+$s.Substring($end)

# Android utiliza una descarga secuencial. Varios CDN no admiten Range y
# con la versión anterior los bloques repetidos dañaban el ZIP.
$s=$s.Replace('if (totalSize > 0 && supportsRanges && totalSize > ChunkSize * 2)','if (!IsAndroid && totalSize > 0 && supportsRanges && totalSize > ChunkSize * 2)')

# Si Content-Length existe, rechazar los truncamientos antes de marcar el 100%.
$anchor='                await dest.FlushAsync(ct);'
if(!$s.Contains($anchor)){throw 'No se encontro el final de DownloadSequentialAsync'}
$verify=@'
                if (totalBytes > 0 && downloadedBytes != totalBytes)
                    throw new IOException($"Descarga incompleta: {downloadedBytes} de {totalBytes} bytes.");
'@
$s=$s.Replace($anchor,$verify+$anchor)

# Reintentos automáticos para conexiones celulares intermitentes, sin reutilizar archivos corruptos.
$anchor='                    await DownloadFileAsync(url, localZip, ct);'
if(!$s.Contains($anchor)){throw 'No se encontro la llamada de descarga'}
$retries=@'
                    int retryDelaySeconds = 2;
                    while (true)
                    {
                        try
                        {
                            // El ZIP oficial terminado se puede instalar incluso sin conexión.
                            bool ready = false;
                            if (File.Exists(localZip) && new FileInfo(localZip).Length == 754017830L)
                            {
                                using var cached = File.OpenRead(localZip);
                                var digest = await System.Security.Cryptography.SHA256.HashDataAsync(cached, ct);
                                ready = Convert.ToHexString(digest).Equals(
                                    "b1f26547c0d5474348130e350b8a45c9b7c854b7f20c6b22875cf487763525a6",
                                    StringComparison.OrdinalIgnoreCase);
                                cached.Close();
                                if (!ready) SafeDeleteFile(localZip);
                            }
                            if (!ready) await DownloadFileAsync(url, localZip, ct);
                            break;
                        }
                        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
                        catch (Exception ex)
                        {
                            SafeDeleteFile(localZip);
                            ct.ThrowIfCancellationRequested();
                            UpdateProgress(p => p.StatusText = $"Descarga en pausa. Reintento en {retryDelaySeconds} s: {ex.Message}");
                            await Task.Delay(TimeSpan.FromSeconds(retryDelaySeconds), ct);
                            retryDelaySeconds = Math.Min(60, retryDelaySeconds * 2);
                        }
                    }
'@
$s=$s.Replace($anchor,$retries.TrimEnd())

# No confundir una página HTML de error (403/404) o ZIP truncado con recursos del juego.
$anchor='            // Extract'
if(!$s.Contains($anchor)){throw 'No se encontro inicio de extraccion'}
$validate=@'
            using (var zip = ZipFile.OpenRead(localZip))
            {
                bool hasGate = zip.Entries.Any(entry => entry.Name.Equals("Gate.bmd", StringComparison.OrdinalIgnoreCase));
                bool hasMaps = zip.Entries.Any(entry => entry.FullName.Replace('\\', '/').Split('/').Any(part => part.StartsWith("World", StringComparison.OrdinalIgnoreCase)));
                if (!hasGate || !hasMaps)
                    throw new InvalidDataException("El ZIP no tiene datos completos: faltan Gate.bmd o mapas World. No uses el Data.zip del GameServer.");
            }

'@
$s=$s.Replace($anchor,$validate+$anchor)

# Marcar como instalacion completa solamente si la extraccion realmente termina y existe Gate.bmd.
$anchor='            await ExtractZipWithProgressAsync(localZip, extractPath, ct);'
if(!$s.Contains($anchor)){throw 'No se encontro extraccion del ZIP'}
$completion=@'
            await ExtractZipWithProgressAsync(localZip, extractPath, ct);
            if (!File.Exists(Path.Combine(extractPath, "Gate.bmd")))
                throw new InvalidDataException("Falta Gate.bmd tras la extraccion.");
            if (!Directory.EnumerateDirectories(extractPath, "World*", SearchOption.TopDirectoryOnly).Any())
                throw new InvalidDataException("La extraccion no contiene mapas World.");
            File.WriteAllText(Path.Combine(extractPath, ".kabra-assets-complete"), "OK");
'@
$s=$s.Replace($anchor,$completion.TrimEnd())
$start=$s.IndexOf('        private static bool CheckAssetsExist(string dataPath)',[StringComparison]::Ordinal)
$end=if($start -ge 0){$s.IndexOf('        private static void SafeDeleteFile(string path)',$start,[StringComparison]::Ordinal)}else{-1}
if($start -lt 0 -or $end -le $start){throw 'Falta comprobador de datos de juego'}
$newChecker=@'
        private static bool CheckAssetsExist(string dataPath)
        {
            return File.Exists(Path.Combine(dataPath, ".kabra-assets-complete"))
                && File.Exists(Path.Combine(dataPath, "Gate.bmd"))
                && Directory.EnumerateDirectories(dataPath, "World*", SearchOption.TopDirectoryOnly).Any();
        }

'@
$s=$s.Substring(0,$start)+$newChecker+$s.Substring($end)

# Extraer ZIP de forma segura, detenerse en errores y acomodar los prefijos Data/ anidados.
$start=$s.IndexOf('        private async Task ExtractZipWithProgressAsync(',[StringComparison]::Ordinal)
$end=if($start -ge 0){$s.IndexOf('        #endregion',$start,[StringComparison]::Ordinal)}else{-1}
if($start -lt 0 -or $end -le $start){throw 'No se encontro bloque de extraccion'}
$newExtraction=@'
        private async Task ExtractZipWithProgressAsync(string zipPath, string outputDirectory, CancellationToken ct)
        {
            await Task.Run(() =>
            {
                using var archive = ZipFile.OpenRead(zipPath);
                var entries = archive.Entries.Where(e => !string.IsNullOrEmpty(e.Name)).ToArray();
                if (entries.Length == 0) throw new InvalidDataException("ZIP sin archivos.");
                string root = Path.GetFullPath(outputDirectory).TrimEnd(Path.DirectorySeparatorChar)
                    + Path.DirectorySeparatorChar;
                int processed = 0;
                foreach (var entry in entries)
                {
                    ct.ThrowIfCancellationRequested();
                    string relative = NormalizeEntryPath(entry.FullName);
                    if (string.IsNullOrWhiteSpace(relative)) continue;
                    string file = Path.GetFullPath(Path.Combine(root, relative));
                    if (!file.StartsWith(root, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidDataException($"Ruta insegura en ZIP: {entry.FullName}");
                    string dir = Path.GetDirectoryName(file);
                    if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
                    try { entry.ExtractToFile(file, overwrite: true); }
                    catch (IOException ex) { throw new IOException($"No se pudo escribir {entry.Name}: {ex.Message}. El ZIP se conserva.", ex); }
                    processed++;
                    if (processed % 8 == 0 || processed == entries.Length)
                    {
                        float progress = (float)processed / entries.Length;
                        UpdateProgress(p => { p.Progress = progress; p.StatusText = $"Extrayendo archivos ({processed}/{entries.Length})"; });
                    }
                }
                UpdateProgress(p => { p.Progress = 1f; p.StatusText = "Archivos extraidos"; });
            }, ct);
        }

        private static string NormalizeEntryPath(string fullName)
        {
            string[] segments = fullName.Replace('\\', '/')
                .Split('/', StringSplitOptions.RemoveEmptyEntries);
            int index = Array.FindIndex(segments,
                x => x.Equals("Data", StringComparison.OrdinalIgnoreCase));
            if (index >= 0 && index + 1 < segments.Length)
                segments = segments[(index + 1)..];
            return segments.Length == 0 ? string.Empty : Path.Combine(segments);
        }

'@
$s=$s.Substring(0,$start)+$newExtraction+$s.Substring($end)

# Nunca continuar al login si se descargaron datos incompletos.
$errorOld='UpdateProgress(p => p.StatusText = "Error al preparar KABRA. Revisá la conexión y reiniciá la aplicación.");'
if(!$s.Contains($errorOld)){throw 'No se encontro salida de error KABRA'}
$s=$s.Replace($errorOld,'UpdateProgress(p => { p.IsDownloading = false; p.StatusText = $"Error de descarga: {ex.Message}"; });')
Set-Content $loadFile -Value $s -Encoding utf8

Write-Host 'KABRA v13: carpeta persistente Android, reintentos, ZIP validado, extraccion segura y marcador de instalacion.'
if ([string]::IsNullOrWhiteSpace($env:KABRA_ASSETS_ZIP_URL)) {
  Write-Warning 'No hay URL KABRA_ASSETS_ZIP_URL: se conserva el origen predeterminado del motor como prueba; necesita una descarga valida para jugar.'
}

# v13b: continuar descargas parcialmente recibidas en lugar de reiniciarlas.
# Un archivo grande puede tardar mas de los 30 minutos del timeout original.
$load=Get-Content $loadFile -Raw
$timeoutOld='private static readonly TimeSpan HttpTimeout = TimeSpan.FromMinutes(30);'
if(!$load.Contains($timeoutOld)){throw 'No se encontro timeout original'}
$load=$load.Replace($timeoutOld,'private static readonly TimeSpan HttpTimeout = Timeout.InfiniteTimeSpan;')
$start=$load.IndexOf('        private async Task DownloadSequentialAsync(',[StringComparison]::Ordinal)
$end=if($start -ge 0){$load.IndexOf('        #endregion',$start,[StringComparison]::Ordinal)}else{-1}
if($start -lt 0 -or $end -lt $start){throw 'Falta downloader secuencial'}
$sequential=@'
        // Descarga Android: un solo stream; reanuda por HTTP Range cuando el host lo permite.
        private async Task DownloadSequentialAsync(string url, string destination, long expectedSize, CancellationToken ct)
        {
            byte[] buffer = ArrayPool<byte>.Shared.Rent(BufferSize);
            try
            {
                long existing = File.Exists(destination) ? new FileInfo(destination).Length : 0;
                // Un archivo supuestamente completo, pero sin la marca de instalado,
                // debe comprobarse de nuevo desde cero (evita conservar ZIP corruptos).
                if (expectedSize > 0 && existing >= expectedSize)
                {
                    SafeDeleteFile(destination);
                    existing = 0;
                }

                using var request = new HttpRequestMessage(HttpMethod.Get, url);
                if (existing > 0) request.Headers.Range = new RangeHeaderValue(existing, null);
                using var response = await DownloadClient.Value.SendAsync(
                    request, HttpCompletionOption.ResponseHeadersRead, ct)
                    .WaitAsync(TimeSpan.FromSeconds(65), ct);
                if (response.StatusCode == HttpStatusCode.RequestedRangeNotSatisfiable)
                {
                    SafeDeleteFile(destination);
                    throw new IOException("El servidor no puede reanudar este archivo. Se reiniciara la descarga.");
                }
                response.EnsureSuccessStatusCode();

                bool resuming = existing > 0 && response.StatusCode == HttpStatusCode.PartialContent;
                var range = response.Content.Headers.ContentRange;
                if (resuming && (range == null || range.From != existing))
                {
                    SafeDeleteFile(destination);
                    throw new IOException("El servidor devolvio un rango incompatible. Se reiniciara la descarga.");
                }
                if (!resuming && response.StatusCode != HttpStatusCode.OK)
                    throw new IOException($"Respuesta de descarga inesperada: {(int)response.StatusCode}");

                long startBytes = resuming ? existing : 0;
                long total = resuming
                    ? (range?.Length ?? (response.Content.Headers.ContentLength.HasValue
                        ? startBytes + response.Content.Headers.ContentLength.Value : expectedSize))
                    : (response.Content.Headers.ContentLength ?? expectedSize);
                long downloaded = startBytes;
                UpdateProgress(p =>
                {
                    p.DownloadedBytes = startBytes;
                    p.TotalBytes = total;
                    p.Progress = total > 0 ? Math.Min(1f, (float)startBytes / total) : 0f;
                    p.IsDownloading = true;
                    p.StatusText = resuming ? "Reanudando descarga de archivos..." : "Descargando archivos...";
                });

                await using var source = await response.Content.ReadAsStreamAsync(ct);
                await using var output = new FileStream(destination,
                    resuming ? FileMode.Append : FileMode.Create, FileAccess.Write, FileShare.None,
                    BufferSize, FileOptions.Asynchronous | FileOptions.SequentialScan);
                var updateClock = Stopwatch.StartNew();
                while (true)
                {
                    // Reintenta cuando la conexion se queda congelada en Android.
                    int read = await source.ReadAsync(buffer.AsMemory(0, BufferSize), ct)
                        .AsTask().WaitAsync(TimeSpan.FromSeconds(50), ct);
                    if (read == 0) break;
                    await output.WriteAsync(buffer.AsMemory(0, read), ct);
                    downloaded += read;
                    if (updateClock.Elapsed >= SpeedUpdateInterval)
                    {
                        ReportProgress(downloaded, total);
                        updateClock.Restart();
                    }
                }
                await output.FlushAsync(ct);
                if (total > 0 && downloaded != total)
                    throw new IOException($"Descarga incompleta: {downloaded} / {total} bytes.");
                if (downloaded == 0)
                    throw new IOException("La descarga no recibio ningun archivo.");
                ReportProgress(downloaded, total > 0 ? total : downloaded);
                UpdateProgress(p => p.StatusText = "Descarga completada");
            }
            finally { ArrayPool<byte>.Shared.Return(buffer); }
        }

'@
$load=$load.Substring(0,$start)+$sequential+$load.Substring($end)
# No borrar archivos parciales en cada reintento: reanudar si existe una respuesta 206.
$line='                            SafeDeleteFile(localZip);'
if(!$load.Contains($line)){throw 'No se encontro limpiador de reintentos'}
$load=$load.Replace($line,'                            // Conservamos el archivo parcial para reanudar por HTTP Range.')
Set-Content -Path $loadFile -Value $load -Encoding utf8
Write-Host 'KABRA v13b: descarga reanudable, comprobacion Content-Range y control de inactividad.'
