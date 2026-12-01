param([string]$ClientDirectory = 'upstream')
$ErrorActionPreference = 'Stop'
$file = Join-Path $ClientDirectory 'Client.Main/Scenes/LoadScene.cs'
$source = (Get-Content $file -Raw).Replace("`r`n", "`n")

$previousRetry = [regex]'(?m)^ {24}catch \(Exception ex\)\n {24}\{\n(?: {28}[^\n]*\n)*? {28}retryDelaySeconds = Math\.Min\(60, retryDelaySeconds \* 2\);\n {24}\}'
$nextRetry = @'
                        catch (Exception ex) when (ex is HttpRequestException or IOException or TimeoutException)
                        {
                            ct.ThrowIfCancellationRequested();
                            if (retryDelaySeconds > 8)
                                throw;

                            UpdateProgress(p => p.StatusText = $"Descarga en pausa. Reintento en {retryDelaySeconds} s…");
                            await Task.Delay(TimeSpan.FromSeconds(retryDelaySeconds), ct);
                            retryDelaySeconds *= 2;
                        }
'@
if (!$previousRetry.IsMatch($source)) { throw 'Android: no se encontró el reintento de descarga.' }
$source = $previousRetry.Replace($source, [System.Text.RegularExpressions.MatchEvaluator]{ param($match) $nextRetry }, 1)

$downloadLine = '                            if (!ready) await DownloadFileAsync(url, localZip, ct);'
$verifiedDownload = @'
                            if (!ready)
                            {
                                await DownloadFileAsync(url, localZip, ct);
                                using var downloaded = File.OpenRead(localZip);
                                var digest = await System.Security.Cryptography.SHA256.HashDataAsync(downloaded, ct);
                                if (!Convert.ToHexString(digest).Equals(
                                    "b1f26547c0d5474348130e350b8a45c9b7c854b7f20c6b22875cf487763525a6",
                                    StringComparison.OrdinalIgnoreCase))
                                {
                                    downloaded.Close();
                                    SafeDeleteFile(localZip);
                                    throw new InvalidDataException("El ZIP recibido no coincide con los recursos oficiales de MU KABRA.");
                                }
                            }
'@
if (!$source.Contains($downloadLine)) { throw 'Android: no se encontró la descarga de recursos.' }
$source = $source.Replace($downloadLine, $verifiedDownload)

$previousOuterCatch = '                    lastError = ex;' + [char]10 + '                    Debug.WriteLine($"[LoadScene] Download failed from {url}: {ex.Message}");'
$nextOuterCatch = '                    if (IsAndroid) throw;' + [char]10 + $previousOuterCatch
if (!$source.Contains($previousOuterCatch)) { throw 'Android: no se encontró el error final de descarga.' }
$source = $source.Replace($previousOuterCatch, $nextOuterCatch)

$previousLoop = '                int processed = 0;' + [char]10 + '                foreach (var entry in entries)'
$nextLoop = @'
                if (IsAndroid)
                {
                    ct.ThrowIfCancellationRequested();
                    long available = GetKabraFreeSpace(root);
                    if (available >= 0)
                    {
                        long required = 0;
                        foreach (var entry in entries)
                        {
                            string relative = NormalizeEntryPath(entry.FullName);
                            if (string.IsNullOrWhiteSpace(relative)) continue;
                            string file = Path.GetFullPath(Path.Combine(root, relative));
                            if (!file.StartsWith(root, StringComparison.Ordinal))
                                throw new InvalidDataException("El ZIP contiene una ruta inválida.");

                            var existing = new FileInfo(file);
                            long existingLength = existing.Exists ? existing.Length : 0;
                            required = checked(required + Math.Max(0, entry.Length - existingLength));
                        }
                        if (available < required)
                            throw new IOException($"Para extraer los archivos necesitás {required / 1048576d:F0} MB libres. Disponibles: {available / 1048576d:F0} MB. El ZIP se conserva.");
                    }
                }

                int processed = 0;
                foreach (var entry in entries)
'@
if (!$source.Contains($previousLoop)) { throw 'Android: no se encontró el bucle de extracción.' }
$source = $source.Replace($previousLoop, $nextLoop)

$helperAnchor = '        private static string NormalizeEntryPath(string fullName)'
$helper = @'
        private static long GetKabraFreeSpace(string root)
        {
            try
            {
                var drive = DriveInfo.GetDrives()
                    .Where(d => root.StartsWith(d.RootDirectory.FullName.TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar,
                        StringComparison.Ordinal))
                    .OrderByDescending(d => d.RootDirectory.FullName.Length)
                    .FirstOrDefault();
                return drive?.AvailableFreeSpace ?? -1;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or PlatformNotSupportedException)
            {
                return -1;
            }
        }

        private static string NormalizeEntryPath(string fullName)
'@
if (!$source.Contains($helperAnchor)) { throw 'Android: no se encontró el normalizador de rutas.' }
$source = $source.Replace($helperAnchor, $helper)
Set-Content $file $source -Encoding utf8NoBOM -NoNewline
