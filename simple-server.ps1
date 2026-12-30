$port = 8080
$root = "C:\Users\AIM\.gemini\antigravity\scratch\business-ops-challenge"
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$port/")
$listener.Start()
Write-Host "Simple server started on port $port"

while($true) {
    $ctx = $listener.GetContext()
    $resp = $ctx.Response
    $path = $ctx.Request.Url.LocalPath.TrimStart('/')
    if ($path -eq "") { $path = "index.html" }
    $file = Join-Path $root $path
    if (Test-Path $file) {
        $content = [IO.File]::ReadAllBytes($file)
        $resp.ContentLength64 = $content.Length
        $resp.OutputStream.Write($content, 0, $content.Length)
    } else {
        $resp.StatusCode = 404
    }
    $resp.Close()
}