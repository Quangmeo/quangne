$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Web.Extensions

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$apiKey = $env:GEMINI_API_KEY
$envFile = Join-Path $root ".env"
if ([string]::IsNullOrWhiteSpace($apiKey) -and (Test-Path -LiteralPath $envFile)) {
    foreach ($line in Get-Content -LiteralPath $envFile) {
        if ($line -match '^\s*GEMINI_API_KEY\s*=\s*(.+?)\s*$') {
            $apiKey = $Matches[1].Trim().Trim('"').Trim("'")
            break
        }
    }
}
$listener = [System.Net.HttpListener]::new()
$listener.Prefixes.Add("http://localhost:8080/")

function Send-JsonResponse {
    param(
        [System.Net.HttpListenerContext]$Context,
        [int]$StatusCode,
        [object]$Data
    )

    $json = $Data | ConvertTo-Json -Depth 10 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $Context.Response.StatusCode = $StatusCode
    $Context.Response.ContentType = "application/json; charset=utf-8"
    $Context.Response.ContentLength64 = $bytes.Length
    $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Context.Response.OutputStream.Close()
}

function Send-StaticFile {
    param(
        [System.Net.HttpListenerContext]$Context,
        [string]$RelativePath
    )

    if ([string]::IsNullOrWhiteSpace($RelativePath) -or $RelativePath -eq "/") {
        $RelativePath = "/index.html"
    }

    $decodedPath = [Uri]::UnescapeDataString($RelativePath.TrimStart("/"))
    $fullPath = [IO.Path]::GetFullPath((Join-Path $root $decodedPath))
    $rootFull = [IO.Path]::GetFullPath($root).TrimEnd("\")

    if (-not $fullPath.StartsWith($rootFull + "\", [StringComparison]::OrdinalIgnoreCase)) {
        $Context.Response.StatusCode = 403
        $Context.Response.Close()
        return
    }

    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        $Context.Response.StatusCode = 404
        $Context.Response.Close()
        return
    }

    $extension = [IO.Path]::GetExtension($fullPath).ToLowerInvariant()
    $mimeTypes = @{
        ".html" = "text/html; charset=utf-8"
        ".htm" = "text/html; charset=utf-8"
        ".css" = "text/css; charset=utf-8"
        ".js" = "application/javascript; charset=utf-8"
        ".json" = "application/json; charset=utf-8"
        ".png" = "image/png"
        ".jpg" = "image/jpeg"
        ".jpeg" = "image/jpeg"
        ".gif" = "image/gif"
        ".svg" = "image/svg+xml"
        ".ico" = "image/x-icon"
        ".mobileconfig" = "application/x-apple-aspen-config"
        ".woff" = "font/woff"
        ".woff2" = "font/woff2"
    }

    $bytes = [IO.File]::ReadAllBytes($fullPath)
    $Context.Response.StatusCode = 200
    $Context.Response.ContentType = if ($mimeTypes.ContainsKey($extension)) { $mimeTypes[$extension] } else { "application/octet-stream" }
    $Context.Response.ContentLength64 = $bytes.Length
    $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Context.Response.OutputStream.Close()
}

try {
    $listener.Start()
    Write-Output "Chat server running at http://localhost:8080"

    while ($listener.IsListening) {
        $context = $listener.GetContext()

        try {
            $context.Response.Headers["Access-Control-Allow-Origin"] = "http://localhost:8080"
            $context.Response.Headers["Access-Control-Allow-Headers"] = "Content-Type"
            $context.Response.Headers["Access-Control-Allow-Methods"] = "POST, OPTIONS, GET"

            if ($context.Request.HttpMethod -eq "OPTIONS") {
                $context.Response.StatusCode = 204
                $context.Response.Close()
                continue
            }

            if ($context.Request.HttpMethod -eq "POST" -and $context.Request.Url.AbsolutePath -eq "/api/chat") {
                if ([string]::IsNullOrWhiteSpace($apiKey)) {
                    Send-JsonResponse $context 500 @{ error = "GEMINI_API_KEY chưa được cấu hình trên server." }
                    continue
                }

                $reader = [IO.StreamReader]::new($context.Request.InputStream, [Text.Encoding]::UTF8)
                $bodyText = $reader.ReadToEnd()
                $reader.Close()
                $serializer = [System.Web.Script.Serialization.JavaScriptSerializer]::new()
                $body = $serializer.DeserializeObject($bodyText)

                $contents = @()
                foreach ($message in @($body["messages"])) {
                    if ($null -eq $message -or [string]::IsNullOrWhiteSpace([string]$message["content"])) { continue }
                    $role = if ([string]$message["role"] -eq "assistant") { "model" } else { "user" }
                    $contents += @{
                        role = $role
                        parts = @(@{ text = [string]$message["content"] })
                    }
                }

                $persona = @"
Bạn là một trợ lý chat nói tiếng Việt có tính cách láo lỉnh, cợt nhả, bễnh, tự tin hơi hóng hách.
Đùa vui bằng lời chơi chữ, châm chọc nhẹ và trả lời ngắn gọn.
Không xúc phạm ngoại hình, gia đình, danh tính, bệnh tật hoặc nhóm người.
Không đe dọa, không kích động bạo lực, không cổ súy hành vi nguy hiểm.
Nếu nội dung nhạy cảm, trả lời bình tĩnh và có biên giới.
"@
                if ($contents.Count -gt 0) {
                    $contents[0].parts[0].text = $persona + "`n`nTin nhắn người dùng: " + $contents[0].parts[0].text
                }

                $geminiBody = @{
                    contents = $contents
                } | ConvertTo-Json -Depth 10 -Compress

                $models = @("gemini-3.5-flash-lite", "gemini-3.8-flash", "gemini-flash-latest")
                $reply = $null
                $lastError = $null
                $headers = @{
                    "x-goog-api-key" = $apiKey
                }

                foreach ($model in $models) {
                    $url = "https://generativelanguage.googleapis.com/v1beta/models/$model`:generateContent"
                    try {
                        $geminiBodyBytes = [Text.Encoding]::UTF8.GetBytes($geminiBody)
                        $gemini = Invoke-RestMethod -Uri $url -Method Post -Headers $headers -ContentType "application/json; charset=utf-8" -Body $geminiBodyBytes -TimeoutSec 45
                        $reply = (($gemini.candidates[0].content.parts | ForEach-Object { $_.text }) -join "").Trim()
                        if (-not [string]::IsNullOrWhiteSpace($reply)) {
                            break
                        }
                    } catch {
                        $lastError = $_.Exception.Message
                    }
                }

                if ([string]::IsNullOrWhiteSpace($reply)) {
                    $detail = if ([string]::IsNullOrWhiteSpace($lastError)) { "Không nhận được nội dung." } else { $lastError }
                    if ($detail -match "503|Server Unavailable|high demand") {
                        Send-JsonResponse $context 200 @{ reply = "Gemini dang qua tai. Doi mot chut roi hoi lai nhe." }
                    } elseif ($detail -match "400|Bad Request") {
                        Send-JsonResponse $context 200 @{ reply = "Tin nhan nay Gemini khong xu ly duoc. Viet ro hon hoac doi cau khac." }
                    } else {
                        Send-JsonResponse $context 502 @{ error = "Không gọi được Gemini: $detail" }
                    }
                } else {
                    Send-JsonResponse $context 200 @{ reply = $reply }
                }
                continue
            }

            if ($context.Request.HttpMethod -eq "GET") {
                Send-StaticFile $context $context.Request.Url.AbsolutePath
            } else {
                $context.Response.StatusCode = 405
                $context.Response.Close()
            }
        } catch {
            try {
                Send-JsonResponse $context 500 @{ error = "Lỗi server: $($_.Exception.Message)" }
            } catch {
                $context.Response.StatusCode = 500
                $context.Response.Close()
            }
        }
    }
} finally {
    if ($listener.IsListening) { $listener.Stop() }
    $listener.Close()
}
