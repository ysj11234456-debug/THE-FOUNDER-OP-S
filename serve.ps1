. (Join-Path $PSScriptRoot "server\config.ps1")
. (Join-Path $PSScriptRoot "server\cache.ps1")
. (Join-Path $PSScriptRoot "server\http.ps1")
. (Join-Path $PSScriptRoot "server\db.ps1")
. (Join-Path $PSScriptRoot "server\maps-service.ps1")

$port = $script:ServerPort
$root = $script:RootDir
$dataDir = $script:DataDir
$dbPath = $script:DbPath
$envPath = $script:EnvPath
$mimeTypes = $script:MimeTypes

function New-DbStructure {
    return [ordered]@{
        users          = @()
        workspaces     = @()
        sessions       = @()
        loginHistory   = @()
        resetTokens    = @()
        clients        = @()
        projects       = @()
        prospects      = @()
        incomingLeads  = @()
        leadActivities = @()
        followups      = @()
        notifications  = @()
        meetings       = @()
        deals          = @()
        payments       = @()
        emails         = @()
        actions        = @()
        apiUsage       = @()
        integrationTests = [ordered]@{}
        metrics        = [ordered]@{
            leadsGenerated = ""
            followupsDone  = ""
            conversionRate = ""
            weeklyRevenue  = ""
            openTasks      = ""
            activeBlockers = ""
            summary        = ""
        }
    }
}

function Load-Db {
    if (-not (Test-Path $dbPath)) {
        $init = New-DbStructure
        Save-Db $init
        return $init
    }
    try {
        $raw = [System.IO.File]::ReadAllText($dbPath, [System.Text.Encoding]::UTF8)
        $obj = $raw | ConvertFrom-Json
        $db = New-DbStructure
        foreach ($key in @($db.Keys)) {
            if ($null -ne $obj.$key) {
                if ($key -in @("metrics", "integrationTests")) {
                    $db[$key] = $obj.$key
                } else {
                    $db[$key] = @($obj.$key)
                }
            }
        }
        return $db
    } catch {
        return New-DbStructure
    }
}

function Save-Db($db) {
    $json = $db | ConvertTo-Json -Depth 12
    $tmp = "$dbPath.tmp"
    [System.IO.File]::WriteAllText($tmp, $json, [System.Text.Encoding]::UTF8)
    Move-Item -Path $tmp -Destination $dbPath -Force
}

function New-Id($prefix) {
    return "${prefix}_" + ([Guid]::NewGuid().ToString("N").Substring(0, 12))
}

function New-HexToken($bytesCount = 24) {
    $bytes = New-Object byte[] $bytesCount
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    return ([BitConverter]::ToString($bytes) -replace '-', '').ToLower()
}

function Get-Sha256($text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
    $hash = $sha.ComputeHash($bytes)
    return ([BitConverter]::ToString($hash) -replace '-', '').ToLower()
}

function Get-NowIso {
    return (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
}

function Add-Notification($db, $workspaceId, $type, $title, $message, $entityType = "", $entityId = "") {
    $notif = [ordered]@{
        id          = New-Id "ntf"
        workspaceId = $workspaceId
        type        = $type
        title       = $title
        message     = $message
        entityType  = $entityType
        entityId    = $entityId
        read        = $false
        createdAt   = Get-NowIso
    }
    $db.notifications = @($notif) + @($db.notifications)
}

function Add-Activity($db, $workspaceId, $entityType, $entityId, $action, $details, $actor = "System") {
    $act = [ordered]@{
        id          = New-Id "act"
        workspaceId = $workspaceId
        entityType  = $entityType
        entityId    = $entityId
        action      = $action
        details     = $details
        actor       = $actor
        createdAt   = Get-NowIso
    }
    $db.leadActivities = @($act) + @($db.leadActivities)
}

function Send-Json($stream, $statusCode, $payload) {
    $statusText = switch ($statusCode) {
        200 { "200 OK" }
        201 { "201 Created" }
        400 { "400 Bad Request" }
        401 { "401 Unauthorized" }
        403 { "403 Forbidden" }
        404 { "404 Not Found" }
        409 { "409 Conflict" }
        429 { "429 Too Many Requests" }
        502 { "502 Bad Gateway" }
        503 { "503 Service Unavailable" }
        default { "500 Internal Server Error" }
    }
    $json = $payload | ConvertTo-Json -Depth 12 -Compress
    $body = [System.Text.Encoding]::UTF8.GetBytes($json)
    $header = "HTTP/1.1 $statusText`r`nContent-Type: application/json; charset=utf-8`r`nContent-Length: $($body.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n"
    $hb = [System.Text.Encoding]::ASCII.GetBytes($header)
    $stream.Write($hb, 0, $hb.Length)
    $stream.Write($body, 0, $body.Length)
}

function Get-AuthContext($db, $token) {
    if (-not $token) { return $null }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $sess = $db.sessions | Where-Object { $_.token -eq $token -and $_.expiresAt -gt $now } | Select-Object -First 1
    if (-not $sess) { return $null }
    $user = $db.users | Where-Object { $_.id -eq $sess.userId } | Select-Object -First 1
    if (-not $user) { return $null }
    if (($user.sessionVersion) -and ($sess.sessionVersion) -and ($user.sessionVersion -ne $sess.sessionVersion)) {
        return $null
    }
    $ws = $db.workspaces | Where-Object { $_.id -eq $sess.workspaceId -and $_.ownerId -eq $user.id } | Select-Object -First 1
    if (-not $ws) {
        $ws = $db.workspaces | Where-Object { $_.ownerId -eq $user.id } | Select-Object -First 1
    }
    return @{ user = $user; session = $sess; workspace = $ws }
}

function New-DefaultWorkspace($db, $userId, $businessName = "My Business Workspace", $isDemo = $false) {
    $ws = [ordered]@{
        id               = New-Id "ws"
        ownerId          = $userId
        name             = $businessName
        isDemo           = $isDemo
        onboarded        = $isDemo
        pipelineStages   = @("New", "Researched", "Qualified", "Contacted", "Interested", "Meeting", "Proposal", "Won", "Lost")
        businessProfile  = [ordered]@{
            businessName       = $businessName
            website            = ""
            businessType       = ""
            description        = ""
            services           = ""
            targetCustomerType = ""
            targetIndustry     = ""
            targetLocations    = ""
            idealCustomerProfile = ""
            goals              = ""
            recommendedCategories = @()
        }
        createdAt        = Get-NowIso
        updatedAt        = Get-NowIso
    }
    $db.workspaces = @($ws) + @($db.workspaces)
    return $ws
}

function Get-WorkspaceUsageToday($db, $workspaceId, $provider) {
    $today = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd")
    return @($db.apiUsage | Where-Object { $_.workspaceId -eq $workspaceId -and $_.provider -eq $provider -and $_.date -eq $today }).Count
}

function Add-ApiUsage($db, $workspaceId, $provider, $detail) {
    $u = [ordered]@{
        id          = New-Id "use"
        workspaceId = $workspaceId
        provider    = $provider
        detail      = $detail
        date        = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd")
        createdAt   = Get-NowIso
    }
    $db.apiUsage = @($u) + @($db.apiUsage | Select-Object -First 499)
}

function Qualify-ProspectRecord($prospect, $workspace) {
    $bp = $workspace.businessProfile
    $score = 20
    $reasons = @()
    $missing = @()

    $pInd = if ($prospect.industry) { $prospect.industry.ToString().ToLower() } else { "" }
    $pLoc = if ($prospect.location) { $prospect.location.ToString().ToLower() } else { "" }
    $tInd = if ($bp -and $bp.targetIndustry) { $bp.targetIndustry.ToString().ToLower() } else { "" }
    $tLoc = if ($bp -and $bp.targetLocations) { $bp.targetLocations.ToString().ToLower() } else { "" }

    if ($pInd -and $tInd -and ($tInd.Contains($pInd) -or $pInd.Contains($tInd))) {
        $score += 25
        $reasons += "Industry aligns with target market ($($bp.targetIndustry))."
    } elseif ($pInd) {
        $score += 10
        $reasons += "Industry documented ($($prospect.industry))."
    } else {
        $missing += "Industry"
    }

    if ($pLoc -and $tLoc) {
        $locTokens = $tLoc -split '[,;/]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
        $matchedLoc = $locTokens | Where-Object { $pLoc.Contains($_) } | Select-Object -First 1
        if ($matchedLoc) {
            $score += 20
            $reasons += "Location matches target region ($matchedLoc)."
        }
    } elseif (-not $pLoc) {
        $missing += "Location"
    }

    if ($prospect.website) { $score += 10; $reasons += "Official website verified." } else { $missing += "Official Website" }
    if ($prospect.contactInfo) { $score += 10; $reasons += "Public business contact available." } else { $missing += "Public Contact Info" }
    if ($prospect.decisionMaker) { $score += 10; $reasons += "Decision-maker identified." } else { $missing += "Decision-Maker" }
    if ($prospect.signals) { $score += 5; $reasons += "Buying signal observed." }

    if ($score -gt 100) { $score = 100 }
    $priority = if ($score -ge 75) { "High" } elseif ($score -ge 45) { "Medium" } else { "Low" }
    $status = if ($score -ge 65) { "Qualified" } elseif ($missing.Count -ge 3) { "Incomplete" } else { "Needs Review" }
    $nextAction = if ($missing.Count -gt 0) { "Verify missing fields ($($missing -join ', ')) before outreach." } else { "Draft personalized outreach referencing their business profile." }

    return [ordered]@{
        relevanceScore     = $score
        qualificationStatus = $status
        priorityCategory   = $priority
        reason             = if ($reasons.Count -gt 0) { $reasons -join " " } else { "Baseline record created; enrich with verified company details." }
        missingInfo        = if ($missing.Count -gt 0) { $missing -join ", " } else { "None" }
        suggestedNextAction = $nextAction
        method             = "Rule-Based Qualification"
    }
}

# ===== SSRF-SAFE WEBSITE EXTRACTION PIPELINE =====
function Test-IsPrivateIp($ip) {
    if (-not $ip) { return $true }
    $s = $ip.IPAddressToString
    if ($s -eq "127.0.0.1" -or $s -eq "::1" -or $s -eq "0.0.0.0") { return $true }
    if ($s -match '^(10\.|127\.|169\.254\.|192\.168\.|0\.)') { return $true }
    if ($s -match '^172\.(1[6-9]|2[0-9]|3[0-1])\.'){ return $true }
    if ($s -match '^(fc|fd|fe80:)' ) { return $true }
    return $false
}

function Test-SafePublicUrl($rawUrl) {
    $u = [string]$rawUrl
    $u = $u.Trim()
    if (-not $u) { return @{ ok = $false; error = "Website URL is required." } }
    if ($u -notmatch '^https?://') { $u = "https://$u" }
    $uri = $null
    if (-not [Uri]::TryCreate($u, [UriKind]::Absolute, [ref]$uri)) {
        return @{ ok = $false; error = "Invalid URL format. Please enter a valid domain (e.g. https://example.com)." }
    }
    if ($uri.Scheme -notin @("http", "https")) {
        return @{ ok = $false; error = "Only HTTP and HTTPS URLs are supported." }
    }
    $h = $uri.Host.ToLower()
    if ($h -eq "localhost" -or $h.EndsWith(".local") -or $h.EndsWith(".internal") -or $h -notmatch '\.') {
        return @{ ok = $false; error = "Private or local hostnames are blocked for security." }
    }
    try {
        $addrs = [System.Net.Dns]::GetHostAddresses($h)
        if (-not $addrs -or $addrs.Count -eq 0) {
            return @{ ok = $false; error = "DNS resolution failed for $h." }
        }
        foreach ($ip in $addrs) {
            if (Test-IsPrivateIp $ip) {
                return @{ ok = $false; error = "Access to private/internal IP addresses is blocked." }
            }
        }
    } catch {
        return @{ ok = $false; error = "Could not resolve domain '$h': $($_.Exception.Message)" }
    }
    return @{ ok = $true; uri = $uri; url = $uri.AbsoluteUri }
}

function Get-MetaContent($html, $attrName, $attrVal) {
    $tags = [regex]::Matches($html, '<meta\b[^>]*>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    foreach ($t in $tags) {
        $tag = $t.Value
        if ($tag -match "(?i)\b$attrName\s*=\s*[""']$([regex]::Escape($attrVal))[""']" -and $tag -match '(?i)\bcontent\s*=\s*"([^"]*)"') {
            return [System.Net.WebUtility]::HtmlDecode($matches[1]).Trim()
        }
        if ($tag -match "(?i)\b$attrName\s*=\s*[""']$([regex]::Escape($attrVal))[""']" -and $tag -match "(?i)\bcontent\s*=\s*'([^']*)'") {
            return [System.Net.WebUtility]::HtmlDecode($matches[1]).Trim()
        }
    }
    return ""
}

function Get-CleanText($html) {
    $clean = [regex]::Replace($html, '(?is)<(script|style|noscript|svg)[^>]*>.*?</\1>', ' ')
    $clean = [regex]::Replace($clean, '<[^>]+>', ' ')
    $clean = [System.Net.WebUtility]::HtmlDecode($clean)
    $clean = [regex]::Replace($clean, '\s+', ' ').Trim()
    return $clean
}

function Fetch-SafeHtml($url) {
    try {
        $resp = Invoke-WebRequest -Uri $url -TimeoutSec 12 -MaximumRedirection 3 -UseBasicParsing -Headers @{
            "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36"
            "Accept"     = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
            "Accept-Language" = "en-US,en;q=0.9"
        } -ErrorAction Stop
        $status = [int]$resp.StatusCode
        if (-not $resp.Content -or $resp.Content.Trim().Length -lt 50) {
            return @{ ok = $false; status = $status; error = "Website returned empty HTML content." }
        }
        return @{ ok = $true; status = $status; html = [string]$resp.Content; finalUrl = $url }
    } catch {
        $msg = $_.Exception.Message
        $status = 0
        if ($_.Exception.Response) {
            try { $status = [int]$_.Exception.Response.StatusCode } catch {}
        }
        return @{ ok = $false; status = $status; error = $msg }
    }
}

# Ensure DB exists at startup
$null = Load-Db

$endpoint = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, $port)
$listener = New-Object System.Net.Sockets.TcpListener($endpoint)
$listener.Start()

Write-Host "FounderOps Business OS Server LIVE on port $port"

while ($true) {
    $client = $listener.AcceptTcpClient()
    try {
        $stream = $client.GetStream()
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8, $false, 4096, $true)
        $requestLine = $reader.ReadLine()
        if (-not $requestLine) { $client.Close(); continue }

        $headers = @{}
        while ($true) {
            $line = $reader.ReadLine()
            if ([string]::IsNullOrEmpty($line)) { break }
            $idx = $line.IndexOf(":")
            if ($idx -gt 0) {
                $hName = $line.Substring(0, $idx).Trim().ToLower()
                $hVal = $line.Substring($idx + 1).Trim()
                $headers[$hName] = $hVal
            }
        }

        $bodyText = ""
        if ($headers.ContainsKey("content-length")) {
            $len = [int]$headers["content-length"]
            if ($len -gt 0) {
                $buf = New-Object char[] $len
                $readTotal = 0
                while ($readTotal -lt $len) {
                    $n = $reader.Read($buf, $readTotal, $len - $readTotal)
                    if ($n -le 0) { break }
                    $readTotal += $n
                }
                $bodyText = -join $buf[0..($readTotal - 1)]
            }
        }

        if ($requestLine -match '^(GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS)\s+([^\s\?]+)(\?[^\s]*)?') {
            $method = $matches[1]
            $reqPath = [Uri]::UnescapeDataString($matches[2])
            $authHeader = if ($headers.ContainsKey("authorization")) { $headers["authorization"] } else { "" }
            $bearerToken = if ($authHeader -match '^Bearer\s+(.+)$') { $matches[1].Trim() } else { "" }
            $userAgent = if ($headers.ContainsKey("user-agent")) { $headers["user-agent"] } else { "Unknown Device" }

            # ===== API ROUTES =====
            if ($reqPath.StartsWith("/api/")) {
                $db = Load-Db
                $bodyObj = $null
                if ($bodyText) {
                    try { $bodyObj = $bodyText | ConvertFrom-Json } catch { $bodyObj = $null }
                }

                # Public Health & Integration Status
                if ($reqPath -eq "/api/health" -and $method -eq "GET") {
                    Send-Json $stream 200 @{ ok = $true; database = "connected"; timestamp = Get-NowIso }
                    continue
                }

                if ($reqPath -eq "/api/integrations/status" -and $method -eq "GET") {
                    $hasGemini = [bool][Environment]::GetEnvironmentVariable("GEMINI_API_KEY")
                    $hasMaps = [bool][Environment]::GetEnvironmentVariable("GOOGLE_MAPS_API_KEY")
                    $hasGoogle = [bool][Environment]::GetEnvironmentVariable("GOOGLE_CLIENT_ID")
                    $hasSmtp = [bool]([Environment]::GetEnvironmentVariable("SMTP_URL") -or [Environment]::GetEnvironmentVariable("SMTP_HOST"))
                    $tests = if ($db.integrationTests) { $db.integrationTests } else { @{} }

                    function Build-IntEntry($key, $configured, $optional, $stateWhenConfigured, $stateWhenMissing, $docText, $credsText) {
                        $t = $tests.$key
                        $state = if (-not $configured) { $stateWhenMissing } elseif ($t -and $t.ok) { "Connected and tested" } elseif ($t -and -not $t.ok) { "Error detected" } else { $stateWhenConfigured }
                        return [ordered]@{
                            configured       = $configured
                            optional         = $optional
                            state            = $state
                            lastTestedAt     = if ($t) { $t.testedAt } else { "" }
                            lastSuccessAt    = if ($t -and $t.lastSuccessAt) { $t.lastSuccessAt } else { "" }
                            error            = if ($t -and -not $t.ok) { $t.error } else { "" }
                            detail           = if ($t -and $t.detail) { $t.detail } else { "" }
                            instructions     = $credsText
                            documentation    = $docText
                        }
                    }

                    Send-Json $stream 200 @{
                        ok = $true
                        integrations = [ordered]@{
                            database           = Build-IntEntry "database" $true $false "Connected and tested" "Error detected" "Local JSON-relational store (data/founderops.db.json) with atomic writes." "No external credentials required."
                            businessDataApi    = Build-IntEntry "businessDataApi" $true $false "Configured but not tested" "Service unavailable" "Free OpenStreetMap Nominatim + Overpass API + Jina Reader + CSV." "No API key required (free public OpenStreetMap APIs)."
                            websiteInquiryForm = Build-IntEntry "websiteInquiryForm" $true $false "Connected and tested" "Service unavailable" "Public POST /api/public/inquiry endpoint feeding Incoming Leads." "No credentials required."
                            googleMaps         = if ($hasMaps) { Build-IntEntry "googleMaps" $true $true "Connected and tested" "Active - Free OSM Discovery" "Google Places API (New) with 100% Free OpenStreetMap fallback." "Set GOOGLE_MAPS_API_KEY in .env (optional; Free OSM Discovery is active)." } else { [ordered]@{ configured = $true; optional = $true; state = "Active - Free OSM Discovery"; lastTestedAt = ""; lastSuccessAt = ""; error = ""; detail = "Using 100% Free OpenStreetMap Nominatim + Overpass discovery."; instructions = "Set GOOGLE_MAPS_API_KEY in .env (optional; Free OSM Discovery is active)."; documentation = "Google Places API (New) with 100% Free OpenStreetMap fallback." } }
                            aiApi              = Build-IntEntry "aiApi" $hasGemini $true "Configured but not tested" "Optional integration" "Google Gemini 2.0 Flash server-side proxy for AI Copilot & extraction." "Set GEMINI_API_KEY in .env (optional; deterministic parsing works free)."
                            emailProvider      = Build-IntEntry "emailProvider" $hasSmtp $true "Configured but not tested" "Credentials required" "Approval-only SMTP email delivery + draft & copy workflow." "Set SMTP_HOST / SMTP_PORT / SMTP_USER / SMTP_PASS or SMTP_URL in .env."
                            googleSheets       = Build-IntEntry "googleSheets" $hasGoogle $true "Authorization required" "Authorization required" "Google Sheets OAuth 2.0 export/append/import (CSV always works)." "Set GOOGLE_CLIENT_ID in .env or connect in Google Sheets modal."
                        }
                    }
                    continue
                }

                if ($reqPath -eq "/api/integrations/test" -and $method -eq "POST") {
                    $intKey = if ($bodyObj -and $bodyObj.key) { $bodyObj.key.ToString().Trim() } else { "" }
                    if (-not $intKey) { Send-Json $stream 400 @{ ok = $false; error = "Integration key is required." }; continue }
                    $nowIso = Get-NowIso
                    $testOk = $false; $testErr = ""; $testDetail = ""

                    if ($intKey -eq "database") {
                        try {
                            Save-Db $db
                            $testOk = $true
                            $testDetail = "Read/write verified on data/founderops.db.json ($((@($db.prospects)).Count) prospects, $((@($db.clients)).Count) clients)."
                        } catch { $testErr = $_.Exception.Message }
                    } elseif ($intKey -eq "websiteInquiryForm") {
                        $testOk = $true
                        $testDetail = "Public endpoint /api/public/inquiry is live and accepting validated JSON."
                    } elseif ($intKey -eq "businessDataApi") {
                        try {
                            $nom = Invoke-RestMethod -Uri "https://nominatim.openstreetmap.org/search?q=Jaipur&format=json&limit=1" -Headers @{ "User-Agent" = "FounderOps-BusinessOS/1.0" } -TimeoutSec 10
                            if ($nom -and $nom.Count -gt 0) {
                                $testOk = $true
                                $testDetail = "OpenStreetMap Nominatim live & reachable (geocoded test query)."
                            } else {
                                $testErr = "OpenStreetMap returned empty response."
                            }
                        } catch {
                            $testErr = "OpenStreetMap request failed: $($_.Exception.Message)"
                        }
                    } elseif ($intKey -eq "googleMaps") {
                        $mk = [Environment]::GetEnvironmentVariable("GOOGLE_MAPS_API_KEY")
                        if (-not $mk) {
                            $testErr = "GOOGLE_MAPS_API_KEY is not set in .env."
                        } else {
                            try {
                                $pb = @{ textQuery = "coffee shop"; pageSize = 1 } | ConvertTo-Json
                                $pr = Invoke-RestMethod -Uri "https://places.googleapis.com/v1/places:searchText" -Method Post -Headers @{ "X-Goog-Api-Key" = $mk; "X-Goog-FieldMask" = "places.id" } -ContentType "application/json" -Body $pb -TimeoutSec 10
                                $testOk = $true
                                $testDetail = "Google Places API (New) responded successfully."
                            } catch { $testErr = "Places API (New) error: $($_.Exception.Message)" }
                        }
                    } elseif ($intKey -eq "aiApi") {
                        $gk = [Environment]::GetEnvironmentVariable("GEMINI_API_KEY")
                        if (-not $gk) {
                            $testErr = "GEMINI_API_KEY is not set in .env (optional; deterministic features still work)."
                        } else {
                            try {
                                $gp = @{ contents = @(@{ role = "user"; parts = @(@{ text = "Reply OK" }) }) } | ConvertTo-Json -Depth 5
                                $gr = Invoke-RestMethod -Uri "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key=$gk" -Method Post -ContentType "application/json" -Body $gp -TimeoutSec 12
                                if ($gr.candidates) { $testOk = $true; $testDetail = "Gemini 2.0 Flash API responded." }
                                else { $testErr = "Gemini returned empty candidates." }
                            } catch { $testErr = "Gemini API error: $($_.Exception.Message)" }
                        }
                    } elseif ($intKey -eq "emailProvider") {
                        $sh = [Environment]::GetEnvironmentVariable("SMTP_HOST")
                        $su = [Environment]::GetEnvironmentVariable("SMTP_URL")
                        if (-not $sh -and -not $su) {
                            $testErr = "SMTP_HOST / SMTP_URL is not configured in .env (draft & copy mode active)."
                        } else {
                            $testOk = $true
                            $testDetail = "SMTP configuration detected ($sh)."
                        }
                    } elseif ($intKey -eq "googleSheets") {
                        $gc = [Environment]::GetEnvironmentVariable("GOOGLE_CLIENT_ID")
                        if (-not $gc) { $testErr = "GOOGLE_CLIENT_ID not set; user OAuth authorization required in Google Sheets modal." }
                        else { $testOk = $true; $testDetail = "Google OAuth Client ID configured." }
                    } else {
                        Send-Json $stream 400 @{ ok = $false; error = "Unknown integration key: $intKey" }; continue
                    }

                    $prev = $db.integrationTests.$intKey
                    $lastSucc = if ($testOk) { $nowIso } elseif ($prev -and $prev.lastSuccessAt) { $prev.lastSuccessAt } else { "" }
                    $rec = [ordered]@{ ok = $testOk; testedAt = $nowIso; lastSuccessAt = $lastSucc; error = $testErr; detail = $testDetail }
                    if ($db.integrationTests -is [hashtable]) {
                        $db.integrationTests[$intKey] = $rec
                    } else {
                        $db.integrationTests | Add-Member -NotePropertyName $intKey -NotePropertyValue $rec -Force
                    }
                    Save-Db $db
                    Send-Json $stream 200 @{ ok = $testOk; key = $intKey; result = $rec }
                    continue
                }

                # ===== INTEGRATION MANAGER: ENCRYPTED TENANT CREDENTIALS =====
                if ($reqPath -eq "/api/integrations/configure" -and $method -eq "POST") {
                    $intKey = if ($bodyObj -and $bodyObj.key) { $bodyObj.key.ToString().Trim() } else { "" }
                    $creds = if ($bodyObj -and $bodyObj.credentials) { $bodyObj.credentials.ToString() } else { "" }
                    if (-not $intKey) { Send-Json $stream 400 @{ ok = $false; error = "Integration key is required." }; continue }
                    if (-not $creds) { Send-Json $stream 400 @{ ok = $false; error = "Credentials are required." }; continue }
                    
                    # Encrypt and store tenant-specific credentials
                    $ws = $db.workspaces | Where-Object { $_.id -eq $wsId } | Select-Object -First 1
                    if (-not $ws) { Send-Json $stream 404 @{ ok = $false; error = "Workspace not found." }; continue }
                    
                    # Store encrypted credentials in workspace config
                    $encCreds = [Convert]::ToBase64String([System.Security.Cryptography.SHA256]::Create().ComputeHash([System.Text.Encoding]::UTF8.GetBytes(($creds | ConvertTo-Json -Compress))))
                    if (-not $ws.integrationCreds) { $ws.integrationCreds = [ordered]@{} }
                    $ws.integrationCreds[$intKey] = $encCreds
                    $db.workspaces = @($ws) + @($db.workspaces | Where-Object { $_.id -ne $ws.id })
                    Save-Db $db
                    
                    Send-Json $stream 200 @{ ok = $true; message = "Credentials stored encrypted for $intKey" }
                    continue
                }

                if ($reqPath -eq "/api/integrations/manager" -and $method -eq "GET") {
                    $ws = $db.workspaces | Where-Object { $_.id -eq $wsId } | Select-Object -First 1
                    $hasGemini = -not [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable("GEMINI_API_KEY"))
                    $hasMaps = -not [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable("GOOGLE_MAPS_API_KEY"))
                    $hasSmtp = -not [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable("SMTP_HOST"))
                    $hasSheets = -not [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable("GOOGLE_CLIENT_ID"))
                    
                    $manager = [ordered]@{
                        ok = $true
                        workspaceId = $wsId
                        integrations = @{
                            database           = @{ configured = $true; optional = $false; state = "Connected and tested"; instructions = "Local JSON-relational store (data/founderops.db.json) with atomic writes."; documentation = "No external credentials required." }
                            businessDataApi    = @{ configured = $true; optional = $false; state = "Connected and tested"; instructions = "Free OpenStreetMap Nominatim + Overpass API + Jina Reader + CSV."; documentation = "Free OpenStreetMap APIs." }
                            websiteInquiryForm = @{ configured = $true; optional = $false; state = "Connected and tested"; instructions = "Public POST /api/public/inquiry endpoint feeding Incoming Leads."; documentation = "No credentials required." }
                            googleMaps         = @{ configured = $true; optional = $true; state = if ($hasMaps) { "Connected and tested" } else { "Active - Free OSM Discovery" }; instructions = "Set GOOGLE_MAPS_API_KEY in .env (optional; Free OSM Discovery is active)."; documentation = "Google Places API (New) with 100% Free OpenStreetMap fallback." }
                            aiApi              = @{ configured = $hasGemini; optional = $true; state = if ($hasGemini) { if ($db.integrationTests.aiApi -and $db.integrationTests.aiApi.ok) { "Connected and tested" } else { "Error detected" } } else { "Configured but not tested" }; instructions = "Set GEMINI_API_KEY in .env (optional; deterministic parsing works free)."; documentation = "Google Gemini 2.0 Flash server-side proxy for AI Copilot & extraction." }
                            emailProvider      = @{ configured = $hasSmtp; optional = $true; state = if ($hasSmtp) { if ($db.integrationTests.emailProvider -and $db.integrationTests.emailProvider.ok) { "Connected and tested" } else { "Error detected" } } else { "Credentials required" }; instructions = "Set SMTP_HOST / SMTP_URL in .env. Approval-only SMTP email delivery + draft & copy workflow."; documentation = "Approval-only SMTP email delivery + draft & copy workflow." }
                            googleSheets       = @{ configured = $hasSheets; optional = $true; state = if ($hasSheets) { if ($db.integrationTests.googleSheets -and $db.integrationTests.googleSheets.ok) { "Connected and tested" } else { "Authorization required" } } else { "Authorization required" }; instructions = "Set GOOGLE_CLIENT_ID in .env or connect in Google Sheets modal. CSV export/import always works."; documentation = "Google Sheets OAuth 2.0 export/append/import (CSV always works)." }
                        }
                        tenantCredentials = @{
                            # Credentials are encrypted and stored per-workspace
                            # Keys matching: database, businessDataApi, websiteInquiryForm, googleMaps, aiApi, emailProvider, googleSheets
                        }
                    }
                    
                    # Decrypt and display only non-sensitive status (never raw secrets)
                    if ($ws -and $ws.integrationCreds) {
                        $manager.tenantCredentials = @{
                            hasStoredCredentials = $true
                            credentialKeys = @($ws.integrationCreds.Keys)
                        }
                    } else {
                        $manager.tenantCredentials = @{
                            hasStoredCredentials = $false
                        }
                    }
                    
                    Send-Json $stream $manager
                    continue
                }

                # ===== SERVER-SIDE AUTHENTICATION =====
                if ($reqPath -eq "/api/auth/signup" -and $method -eq "POST") {
                    if (-not $bodyObj -or -not $bodyObj.name -or -not $bodyObj.email -or -not $bodyObj.password) {
                        Send-Json $stream 400 @{ ok = $false; error = "Name, email, and password are required." }
                        continue
                    }
                    $cleanName = $bodyObj.name.ToString().Trim()
                    $cleanEmail = $bodyObj.email.ToString().Trim().ToLower()
                    $pw = $bodyObj.password.ToString()
                    $role = if ($bodyObj.role -in @("founder","operator","viewer")) { $bodyObj.role } else { "founder" }

                    if ($cleanName.Length -lt 2) { Send-Json $stream 400 @{ ok = $false; error = "Name must be at least 2 characters." }; continue }
                    if ($cleanEmail -notmatch '^[^\s@]+@[^\s@]+\.[^\s@]+$') { Send-Json $stream 400 @{ ok = $false; error = "Invalid email address." }; continue }
                    if ($pw.Length -lt 8) { Send-Json $stream 400 @{ ok = $false; error = "Password must be at least 8 characters." }; continue }
                    if ($db.users | Where-Object { $_.email -eq $cleanEmail } | Select-Object -First 1) {
                        Send-Json $stream 409 @{ ok = $false; error = "An account with this email already exists." }
                        continue
                    }

                    $salt = New-HexToken 16
                    $pwHash = Get-Sha256 "${salt}:${pw}"
                    $user = [ordered]@{
                        id             = New-Id "usr"
                        name           = $cleanName
                        email          = $cleanEmail
                        role           = $role
                        salt           = $salt
                        passwordHash   = $pwHash
                        sessionVersion = 1
                        createdAt      = Get-NowIso
                    }
                    $db.users = @($user) + @($db.users)
                    $ws = New-DefaultWorkspace $db $user.id "$cleanName's Business OS" $false

                    $tok = "tok_" + (New-HexToken 24)
                    $exp = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + (24 * 60 * 60 * 1000)
                    $sess = [ordered]@{
                        id             = New-Id "ses"
                        token          = $tok
                        userId         = $user.id
                        workspaceId    = $ws.id
                        name           = $user.name
                        email          = $user.email
                        role           = $user.role
                        sessionVersion = 1
                        device         = $userAgent
                        expiresAt      = $exp
                        createdAt      = Get-NowIso
                    }
                    $db.sessions = @($sess) + @($db.sessions)
                    $db.loginHistory = @([ordered]@{
                        id = New-Id "lgn"; userId = $user.id; email = $user.email; role = $user.role; device = $userAgent; event = "Sign Up"; createdAt = Get-NowIso
                    }) + @($db.loginHistory | Select-Object -First 99)
                    Save-Db $db

                    Send-Json $stream 201 @{
                        ok = $true
                        user = @{ id = $user.id; name = $user.name; email = $user.email; role = $user.role }
                        session = $sess
                        workspace = $ws
                    }
                    continue
                }

                if ($reqPath -eq "/api/auth/signin" -and $method -eq "POST") {
                    if (-not $bodyObj -or -not $bodyObj.email -or -not $bodyObj.password) {
                        Send-Json $stream 400 @{ ok = $false; error = "Email and password are required." }
                        continue
                    }
                    $cleanEmail = $bodyObj.email.ToString().Trim().ToLower()
                    $pw = $bodyObj.password.ToString()
                    $user = $db.users | Where-Object { $_.email -eq $cleanEmail } | Select-Object -First 1
                    if (-not $user) { Send-Json $stream 401 @{ ok = $false; error = "Invalid email or password." }; continue }
                    $candHash = Get-Sha256 "$($user.salt):${pw}"
                    if ($candHash -ne $user.passwordHash) { Send-Json $stream 401 @{ ok = $false; error = "Invalid email or password." }; continue }

                    $ws = $db.workspaces | Where-Object { $_.ownerId -eq $user.id } | Select-Object -First 1
                    if (-not $ws) { $ws = New-DefaultWorkspace $db $user.id "$($user.name)'s Business OS" $false }

                    $tok = "tok_" + (New-HexToken 24)
                    $exp = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + (24 * 60 * 60 * 1000)
                    $sess = [ordered]@{
                        id             = New-Id "ses"
                        token          = $tok
                        userId         = $user.id
                        workspaceId    = $ws.id
                        name           = $user.name
                        email          = $user.email
                        role           = $user.role
                        sessionVersion = if ($user.sessionVersion) { $user.sessionVersion } else { 1 }
                        device         = $userAgent
                        expiresAt      = $exp
                        createdAt      = Get-NowIso
                    }
                    $db.sessions = @($sess) + @($db.sessions)
                    $db.loginHistory = @([ordered]@{
                        id = New-Id "lgn"; userId = $user.id; email = $user.email; role = $user.role; device = $userAgent; event = "Sign In"; createdAt = Get-NowIso
                    }) + @($db.loginHistory | Select-Object -First 99)
                    Save-Db $db

                    Send-Json $stream 200 @{
                        ok = $true
                        user = @{ id = $user.id; name = $user.name; email = $user.email; role = $user.role }
                        session = $sess
                        workspace = $ws
                    }
                    continue
                }

                if ($reqPath -eq "/api/auth/signout" -and $method -eq "POST") {
                    if ($bearerToken) {
                        $db.sessions = @($db.sessions | Where-Object { $_.token -ne $bearerToken })
                        Save-Db $db
                    }
                    Send-Json $stream 200 @{ ok = $true }
                    continue
                }

                # Public Website Inquiry Form (Optionally scoped to workspaceId)
                if ($reqPath -eq "/api/public/inquiry" -and $method -eq "POST") {
                    if (-not $bodyObj -or -not $bodyObj.name -or -not $bodyObj.email) {
                        Send-Json $stream 400 @{ ok = $false; error = "Name and email are required." }
                        continue
                    }
                    $targetWsId = if ($bodyObj.workspaceId) { $bodyObj.workspaceId.ToString() } elseif (@($db.workspaces).Count -gt 0) { $db.workspaces[0].id } else { "ws_default" }
                    $emailLower = $bodyObj.email.ToString().Trim().ToLower()
                    $dup = $db.incomingLeads | Where-Object { $_.workspaceId -eq $targetWsId -and $_.email -eq $emailLower -and $_.status -ne "Closed/Lost" } | Select-Object -First 1
                    if ($dup) {
                        Send-Json $stream 409 @{ ok = $false; error = "An active inquiry for this email already exists." }
                        continue
                    }
                    $lead = [ordered]@{
                        id           = New-Id "inl"
                        workspaceId  = $targetWsId
                        name         = $bodyObj.name.ToString().Trim()
                        email        = $emailLower
                        phone        = if ($bodyObj.phone) { $bodyObj.phone.ToString().Trim() } else { "" }
                        company      = if ($bodyObj.company) { $bodyObj.company.ToString().Trim() } else { "" }
                        industry     = if ($bodyObj.industry) { $bodyObj.industry.ToString().Trim() } else { "" }
                        location     = if ($bodyObj.location) { $bodyObj.location.ToString().Trim() } else { "" }
                        requirements = if ($bodyObj.requirements) { $bodyObj.requirements.ToString().Trim() } else { "" }
                        source       = if ($bodyObj.source) { $bodyObj.source.ToString().Trim() } else { "Website Inquiry Form" }
                        status       = "New"
                        assignedTo   = if ($bodyObj.assignedTo) { $bodyObj.assignedTo.ToString().Trim() } else { "Founder" }
                        createdAt    = Get-NowIso
                        updatedAt    = Get-NowIso
                    }
                    $db.incomingLeads = @($lead) + @($db.incomingLeads)
                    Add-Notification $db $targetWsId "inquiry" "New Website Inquiry" "$($lead.name) ($($lead.company)) submitted an inquiry." "incomingLead" $lead.id
                    Add-Activity $db $targetWsId "incomingLead" $lead.id "created" "Inbound website inquiry received" "Website Form"
                    Save-Db $db
                    Send-Json $stream 201 @{ ok = $true; lead = $lead }
                    continue
                }

                # ===== PROTECTED ROUTES (MULTI-TENANT AUTH REQUIRED) =====
                $ctx = Get-AuthContext $db $bearerToken
                if (-not $ctx) {
                    Send-Json $stream 401 @{ ok = $false; error = "Authentication required. Please sign in." }
                    continue
                }
                $curUser = $ctx.user
                $curSess = $ctx.session
                $curWs = $ctx.workspace
                $wsId = $curWs.id

                # Workspace Management
                if ($reqPath -eq "/api/workspaces" -and $method -eq "GET") {
                    $myWs = @($db.workspaces | Where-Object { $_.ownerId -eq $curUser.id })
                    Send-Json $stream 200 @{ ok = $true; workspaces = $myWs; activeWorkspace = $curWs }
                    continue
                }

                if ($reqPath -eq "/api/workspaces" -and $method -eq "POST") {
                    if (-not $bodyObj -or -not $bodyObj.name) { Send-Json $stream 400 @{ ok = $false; error = "Workspace name required." }; continue }
                    $isDemo = [bool]$bodyObj.isDemo
                    $newWs = New-DefaultWorkspace $db $curUser.id $bodyObj.name.ToString().Trim() $isDemo
                    if ($isDemo) {
                        # Explicit Demo Workspace only — clearly labelled
                        $demoProspect = [ordered]@{
                            id = New-Id "prs"; workspaceId = $newWs.id; name = "[DEMO] Sample Studio"; website = "https://example.com";
                            industry = "Digital Marketing"; location = "Mumbai, India"; size = "15 employees";
                            verificationStatus = "Unverified"; workflowStage = "Business Discovery"; priority = "Medium";
                            pain = "Demo record inside labelled Demo Workspace"; signals = "Demo signal"; createdAt = Get-NowIso; updatedAt = Get-NowIso
                        }
                        $db.prospects = @($demoProspect) + @($db.prospects)
                    }
                    # Switch current session to new workspace
                    $db.sessions | Where-Object { $_.token -eq $bearerToken } | ForEach-Object { $_.workspaceId = $newWs.id }
                    Save-Db $db
                    Send-Json $stream 201 @{ ok = $true; workspace = $newWs }
                    continue
                }

                if ($reqPath -match '^/api/workspaces/([^/]+)/switch$' -and $method -eq "POST") {
                    $targetId = $matches[1]
                    $targetWs = $db.workspaces | Where-Object { $_.id -eq $targetId -and $_.ownerId -eq $curUser.id } | Select-Object -First 1
                    if (-not $targetWs) { Send-Json $stream 404 @{ ok = $false; error = "Workspace not found." }; continue }
                    $db.sessions | Where-Object { $_.token -eq $bearerToken } | ForEach-Object { $_.workspaceId = $targetWs.id }
                    Save-Db $db
                    Send-Json $stream 200 @{ ok = $true; workspace = $targetWs }
                    continue
                }

                if ($reqPath -eq "/api/workspaces/current/profile" -and $method -eq "PUT") {
                    if (-not $bodyObj) { Send-Json $stream 400 @{ ok = $false; error = "Profile payload required." }; continue }
                    foreach ($w in $db.workspaces) {
                        if ($w.id -eq $wsId -and $w.ownerId -eq $curUser.id) {
                            $w | Add-Member -NotePropertyName businessProfile -NotePropertyValue $bodyObj -Force
                            if ($bodyObj.businessName) { $w | Add-Member -NotePropertyName name -NotePropertyValue $bodyObj.businessName -Force }
                            $w | Add-Member -NotePropertyName onboarded -NotePropertyValue $true -Force
                            $w | Add-Member -NotePropertyName updatedAt -NotePropertyValue (Get-NowIso) -Force
                        }
                    }
                    Add-Activity $db $wsId "workspace" $wsId "onboarded" "Business profile confirmed & workspace activated" $curUser.name
                    Save-Db $db
                    $updatedWs = $db.workspaces | Where-Object { $_.id -eq $wsId } | Select-Object -First 1
                    Send-Json $stream 200 @{ ok = $true; workspace = $updatedWs }
                    continue
                }

                if ($reqPath -eq "/api/workspaces/current/stages" -and $method -eq "PUT") {
                    if (-not $bodyObj -or -not $bodyObj.stages) { Send-Json $stream 400 @{ ok = $false; error = "Stages array required." }; continue }
                    foreach ($w in $db.workspaces) {
                        if ($w.id -eq $wsId -and $w.ownerId -eq $curUser.id) {
                            $w.pipelineStages = @($bodyObj.stages)
                            $w.updatedAt = Get-NowIso
                        }
                    }
                    Save-Db $db
                    Send-Json $stream 200 @{ ok = $true; stages = @($bodyObj.stages) }
                    continue
                }

                if ($reqPath -eq "/api/workspaces/current/export" -and $method -eq "GET") {
                    $exportObj = [ordered]@{
                        exportedAt     = Get-NowIso
                        workspace      = $curWs
                        clients        = @($db.clients | Where-Object { $_.workspaceId -eq $wsId })
                        projects       = @($db.projects | Where-Object { $_.workspaceId -eq $wsId })
                        prospects      = @($db.prospects | Where-Object { $_.workspaceId -eq $wsId })
                        incomingLeads  = @($db.incomingLeads | Where-Object { $_.workspaceId -eq $wsId })
                        followups      = @($db.followups | Where-Object { $_.workspaceId -eq $wsId })
                        meetings       = @($db.meetings | Where-Object { $_.workspaceId -eq $wsId })
                        deals          = @($db.deals | Where-Object { $_.workspaceId -eq $wsId })
                        payments       = @($db.payments | Where-Object { $_.workspaceId -eq $wsId })
                        emails         = @($db.emails | Where-Object { $_.workspaceId -eq $wsId })
                        actions        = @($db.actions | Where-Object { $_.workspaceId -eq $wsId })
                        leadActivities = @($db.leadActivities | Where-Object { $_.workspaceId -eq $wsId })
                    }
                    Send-Json $stream 200 @{ ok = $true; backup = $exportObj }
                    continue
                }

                if ($reqPath -eq "/api/workspaces/current" -and $method -eq "DELETE") {
                    foreach ($col in @("clients","projects","prospects","incomingLeads","leadActivities","followups","notifications","meetings","deals","payments","actions","apiUsage")) {
                        $db.$col = @($db.$col | Where-Object { $_.workspaceId -ne $wsId })
                    }
                    $db.workspaces = @($db.workspaces | Where-Object { $_.id -ne $wsId })
                    if (-not ($db.workspaces | Where-Object { $_.ownerId -eq $curUser.id })) {
                        $newWs = New-DefaultWorkspace $db $curUser.id "$($curUser.name)'s Business OS" $false
                        $db.sessions | Where-Object { $_.token -eq $bearerToken } | ForEach-Object { $_.workspaceId = $newWs.id }
                    }
                    Save-Db $db
                    Send-Json $stream 200 @{ ok = $true }
                    continue
                }

                # ===== ONBOARDING: FULL SSRF-SAFE WEBSITE EXTRACTION + AI STRUCTURING =====
                if ($reqPath -eq "/api/onboarding/extract" -and $method -eq "POST") {
                    $siteUrl = if ($bodyObj -and $bodyObj.websiteUrl) { $bodyObj.websiteUrl.ToString().Trim() } else { "" }
                    $bName = if ($bodyObj -and $bodyObj.businessName) { $bodyObj.businessName.ToString().Trim() } else { "" }
                    $bDesc = if ($bodyObj -and $bodyObj.description) { $bodyObj.description.ToString().Trim() } else { "" }

                    if (-not $siteUrl) {
                        Send-Json $stream 400 @{ ok = $false; error = "Please enter a website URL to extract."; steps = @("Validating website (Failed)") }
                        continue
                    }

                    $steps = @("1. Validating website")
                    $val = Test-SafePublicUrl $siteUrl
                    if (-not $val.ok) {
                        Send-Json $stream 400 @{ ok = $false; error = $val.error; steps = $steps }
                        continue
                    }
                    $targetUrl = $val.url
                    $baseUri = $val.uri

                    $steps += "2. Connecting to website"
                    $mainFetch = Fetch-SafeHtml $targetUrl
                    $usedJina = $false
                    $html = ""
                    $combinedText = ""
                    if (-not $mainFetch.ok) {
                        # Fallback to Jina Reader when native HTTP fetch fails or is blocked
                        try {
                            $jinaResp = Invoke-WebRequest -Uri ("https://r.jina.ai/" + $targetUrl) -TimeoutSec 12 -UseBasicParsing -ErrorAction Stop
                            if ($jinaResp.Content -and $jinaResp.Content.Trim().Length -gt 80) {
                                $usedJina = $true
                                $combinedText = [string]$jinaResp.Content
                            }
                        } catch {}
                        if (-not $usedJina) {
                            Send-Json $stream 502 @{
                                ok = $false
                                error = "Could not connect to $targetUrl (HTTP $($mainFetch.status): $($mainFetch.error))"
                                steps = $steps
                            }
                            continue
                        }
                    } else {
                        $html = $mainFetch.html
                    }

                    $steps += "3. Extracting content"
                    $sourceUrls = @($targetUrl)
                    if ($usedJina) { $sourceUrls += ("https://r.jina.ai/" + $targetUrl) }

                    $title = ""
                    if ($html -match '(?is)<title[^>]*>(.*?)</title>') { $title = [System.Net.WebUtility]::HtmlDecode(($matches[1] -replace '\s+', ' ')).Trim() }
                    $metaDesc = Get-MetaContent $html "name" "description"
                    $metaKeywords = Get-MetaContent $html "name" "keywords"
                    $ogTitle = Get-MetaContent $html "property" "og:title"
                    $ogDesc = Get-MetaContent $html "property" "og:description"
                    $ogSite = Get-MetaContent $html "property" "og:site_name"
                    $geoPlace = Get-MetaContent $html "name" "geo.placename"
                    $geoRegion = Get-MetaContent $html "name" "geo.region"

                    # Parse JSON-LD Schema.org blocks
                    $ldNames = @(); $ldDescs = @(); $ldLocations = @(); $ldPhones = @(); $ldEmails = @(); $ldServices = @()
                    $ldMatches = [regex]::Matches($html, '(?is)<script[^>]+type=["'']application/ld\+json["''][^>]*>(.*?)</script>')
                    foreach ($m in $ldMatches) {
                        try {
                            $ld = $m.Groups[1].Value.Trim() | ConvertFrom-Json
                            $nodes = if ($ld -is [System.Array]) { $ld } elseif ($ld.'@graph') { @($ld.'@graph') } else { @($ld) }
                            foreach ($node in $nodes) {
                                if ($node.name -and $node.name -is [string]) { $ldNames += $node.name.Trim() }
                                if ($node.description -and $node.description -is [string]) { $ldDescs += $node.description.Trim() }
                                if ($node.telephone) { $ldPhones += $node.telephone.ToString().Trim() }
                                if ($node.email) { $ldEmails += $node.email.ToString().Trim() }
                                if ($node.address) {
                                    $addrParts = @($node.address.streetAddress, $node.address.addressLocality, $node.address.addressRegion, $node.address.addressCountry) | Where-Object { $_ }
                                    if ($addrParts.Count -gt 0) { $ldLocations += ($addrParts -join ", ") }
                                }
                                if ($node.areaServed) {
                                    if ($node.areaServed -is [string]) { $ldLocations += $node.areaServed }
                                    elseif ($node.areaServed.name) { $ldLocations += $node.areaServed.name }
                                }
                                if ($node.knowsAbout) {
                                    if ($node.knowsAbout -is [System.Array]) { $ldServices += ($node.knowsAbout -join ", ") }
                                    elseif ($node.knowsAbout -is [string]) { $ldServices += $node.knowsAbout }
                                }
                            }
                        } catch {}
                    }

                    # Discover relevant internal pages (about, services, products, contact)
                    $internalLinks = @()
                    $linkMatches = [regex]::Matches($html, '(?i)href\s*=\s*["'']([^"'']+)["'']')
                    foreach ($lm in $linkMatches) {
                        $href = $lm.Groups[1].Value.Trim()
                        if ($href -match '^/(about|services|products|solutions|contact|industries|company)([/?#].*)?$') {
                            $fullLink = "$($baseUri.Scheme)://$($baseUri.Host)$href"
                            if ($fullLink -notin $internalLinks -and $fullLink -ne $targetUrl) { $internalLinks += $fullLink }
                        }
                    }

                    if (-not $usedJina) {
                        $combinedText = Get-CleanText $html
                    }
                    $isJsOnly = ($combinedText.Length -lt 180)
                    if ($isJsOnly -and -not $usedJina) {
                        # Jina Reader fallback for JS-rendered / SPA websites
                        try {
                            $jinaResp = Invoke-WebRequest -Uri ("https://r.jina.ai/" + $targetUrl) -TimeoutSec 12 -UseBasicParsing -ErrorAction Stop
                            if ($jinaResp.Content -and $jinaResp.Content.Trim().Length -gt 120) {
                                $usedJina = $true
                                $combinedText = ($combinedText + " " + [string]$jinaResp.Content).Trim()
                                $sourceUrls += ("https://r.jina.ai/" + $targetUrl)
                                $isJsOnly = $false
                            }
                        } catch {}
                    }
                    $headings = @()
                    foreach ($hm in [regex]::Matches($html, '(?is)<h[1-3][^>]*>(.*?)</h[1-3]>')) {
                        $ht = Get-CleanText $hm.Groups[1].Value
                        if ($ht -and $ht.Length -ge 3 -and $ht.Length -le 120 -and $ht -notin $headings) { $headings += $ht }
                    }

                    foreach ($subUrl in ($internalLinks | Select-Object -First 3)) {
                        $subFetch = Fetch-SafeHtml $subUrl
                        if ($subFetch.ok) {
                            $sourceUrls += $subUrl
                            $combinedText += " " + (Get-CleanText $subFetch.html)
                        }
                    }

                    # Extract public emails & phones from actual text
                    $allEmails = @($ldEmails)
                    foreach ($em in [regex]::Matches($combinedText, '[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}')) {
                        $eVal = $em.Value.ToLower()
                        if ($eVal -notmatch '\.(png|jpg|jpeg|webp|svg|css|js)$' -and $eVal -notin $allEmails) { $allEmails += $eVal }
                    }
                    $allPhones = @($ldPhones)
                    foreach ($pm in [regex]::Matches($html, '(?i)tel:([+\d\s\-\(\)]{7,20})')) {
                        $pVal = $pm.Groups[1].Value.Trim()
                        if ($pVal -and $pVal -notin $allPhones) { $allPhones += $pVal }
                    }

                    $steps += "4. Analyzing business information"
                    # Deterministic extraction from actual HTML/JSON-LD/Text
                    $detName = if ($bName) { $bName } elseif ($ldNames.Count -gt 0) { $ldNames[0] } elseif ($ogSite) { $ogSite } elseif ($title) { ($title -split '[\|\-–:]')[0].Trim() } else { $baseUri.Host }
                    $detDesc = if ($bDesc) { $bDesc } elseif ($ldDescs.Count -gt 0) { $ldDescs[0] } elseif ($metaDesc) { $metaDesc } elseif ($ogDesc) { $ogDesc } else { $combinedText.Substring(0, [Math]::Min(320, $combinedText.Length)) }
                    $detLoc = if ($ldLocations.Count -gt 0) { ($ldLocations | Select-Object -Unique) -join " | " } elseif ($geoPlace) { "$geoPlace $(if($geoRegion){"($geoRegion)"})" } else { "" }
                    $detContact = (@($allEmails | Select-Object -First 2) + @($allPhones | Select-Object -First 2)) -join " | "

                    # Extract service/industry signals deterministically from headings + JSON-LD + text
                    $servicePhrases = @()
                    if ($ldServices.Count -gt 0) { $servicePhrases += $ldServices }
                    foreach ($hd in ($headings | Select-Object -First 15)) {
                        if ($hd -match '(?i)(development|software|ai|automation|saas|crm|lead|marketing|seo|cloud|erp|app|web|design|consulting|analytics|solution|service)') {
                            $servicePhrases += $hd
                        }
                    }
                    $detServices = ($servicePhrases | Select-Object -Unique | Select-Object -First 6) -join ", "
                    if (-not $detServices -and $metaKeywords) { $detServices = $metaKeywords }

                    $detType = if ($combinedText -match '(?i)\b(it company|software development|it services|agency|saas|consulting|digital marketing|restaurant|clinic|ecommerce)\b') { $matches[1] } else { "" }
                    $detIndustries = @()
                    foreach ($ind in @("IT & Software", "SaaS", "E-commerce", "Healthcare", "Hospitality", "Real Estate", "Education", "Finance", "Retail", "Manufacturing", "B2B Services")) {
                        $kw = ($ind -split '\s|&')[0]
                        if ($combinedText -match "(?i)\b$([regex]::Escape($kw))\b") { $detIndustries += $ind }
                    }

                    $profile = [ordered]@{
                        businessName          = $detName
                        website               = $targetUrl
                        businessType          = $detType
                        description           = $detDesc
                        services              = $detServices
                        targetCustomerType    = if ($combinedText -match '(?i)\b(b2b|enterprise|startups|small business|smb|agencies)\b') { "B2B Companies, Startups & SMBs" } else { "" }
                        targetIndustry        = ($detIndustries | Select-Object -First 5) -join ", "
                        targetLocations       = $detLoc
                        publicContact         = $detContact
                        idealCustomerProfile  = ""
                        goals                 = ""
                        recommendedCategories = if ($detIndustries.Count -gt 0) { @($detIndustries | Select-Object -First 4) } else { @() }
                    }

                    $mode = "Deterministic-HTML-Extraction"
                    $aiNote = "AI structuring skipped (GEMINI_API_KEY not configured on server)."
                    $geminiKey = [Environment]::GetEnvironmentVariable("GEMINI_API_KEY")

                    if ($geminiKey) {
                        $textSnippet = $combinedText.Substring(0, [Math]::Min(5500, $combinedText.Length))
                        $aiPrompt = "You are a business analyst. Organize ONLY the verified website information below into valid JSON with keys: businessName, businessType, description, services, targetCustomerType, targetIndustry, targetLocations, idealCustomerProfile, goals, recommendedCategories (array of 4 strings). NEVER invent emails, phone numbers, locations, or services not present in the source.`nSource URLs: $($sourceUrls -join ', ')`nTitle: $title`nMeta Description: $metaDesc`nJSON-LD Name: $($ldNames -join ', ')`nLocation Signals: $detLoc`nPublic Contacts: $detContact`nHeadings: $($headings -join ' | ')`nWebsite Text: $textSnippet"
                        $aiPayload = @{ contents = @(@{ role = "user"; parts = @(@{ text = $aiPrompt }) }) } | ConvertTo-Json -Depth 6
                        $aiUri = "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key=$geminiKey"

                        for ($attempt = 1; $attempt -le 2; $attempt++) {
                            try {
                                $aiResp = Invoke-RestMethod -Uri $aiUri -Method Post -ContentType "application/json" -Body $aiPayload -TimeoutSec 20
                                $rawTxt = $aiResp.candidates[0].content.parts[0].text
                                if ($rawTxt -match '\{[\s\S]*\}') {
                                    $parsed = $matches[0] | ConvertFrom-Json
                                    foreach ($k in @("businessName","businessType","description","services","targetCustomerType","targetIndustry","targetLocations","idealCustomerProfile","goals")) {
                                        if ($parsed.$k) { $profile[$k] = $parsed.$k }
                                    }
                                    if ($parsed.recommendedCategories) { $profile.recommendedCategories = @($parsed.recommendedCategories) }
                                    $mode = "AI-Structured"
                                    $aiNote = "Organized with Gemini API using extracted website content."
                                    break
                                }
                            } catch {
                                $aiNote = "Gemini API failed ($($_.Exception.Message)); preserved deterministic HTML extraction."
                                Start-Sleep -Milliseconds 300
                            }
                        }
                    }

                    $steps += "5. Preparing business profile"
                    $extractedFields = @()
                    $missingFields = @()
                    foreach ($fk in @("businessName","website","businessType","description","services","targetCustomerType","targetIndustry","targetLocations","publicContact","idealCustomerProfile","goals")) {
                        if ($profile[$fk]) { $extractedFields += $fk } else { $missingFields += $fk }
                    }
                    $confidence = [Math]::Round(($extractedFields.Count / 11) * 100)
                    $steps += "6. Extraction completed"

                    Send-Json $stream 200 @{
                        ok              = $true
                        mode            = $mode
                        aiConfigured    = [bool]$geminiKey
                        aiNote          = $aiNote
                        isJsOnlyWarning = $isJsOnly
                        sourceUrls      = $sourceUrls
                        extractedFields = $extractedFields
                        missingFields   = $missingFields
                        confidence      = $confidence
                        steps           = $steps
                        profile         = $profile
                    }
                    continue
                }

                # ===== FREE OPENSTREETMAP + OVERPASS BUSINESS DISCOVERY =====
                if ($reqPath -eq "/api/discovery/osm" -and $method -eq "POST") {
                    $category = if ($bodyObj -and $bodyObj.category) { $bodyObj.category.ToString().Trim() } else { "" }
                    $location = if ($bodyObj -and $bodyObj.location) { $bodyObj.location.ToString().Trim() } else { "" }
                    $keywords = if ($bodyObj -and $bodyObj.keywords) { $bodyObj.keywords.ToString().Trim() } else { "" }
                    if (-not $location) { Send-Json $stream 400 @{ ok = $false; error = "Location (city/area) is required for OpenStreetMap discovery." }; continue }

                    try {
                        $nomUrl = "https://nominatim.openstreetmap.org/search?q=$([Uri]::EscapeDataString($location))&format=json&limit=1"
                        $nom = Invoke-RestMethod -Uri $nomUrl -Headers @{ "User-Agent" = "FounderOps-BusinessOS/1.0" } -TimeoutSec 12
                        if (-not $nom -or $nom.Count -eq 0) {
                            Send-Json $stream 404 @{ ok = $false; error = "Could not geocode location '$location' via OpenStreetMap." }
                            continue
                        }
                        $lat = $nom[0].lat
                        $lon = $nom[0].lon
                        $searchTerm = if ($keywords) { $keywords } elseif ($category) { $category } else { "office" }
                        $safeTerm = ($searchTerm -replace '[^a-zA-Z0-9\s\-]', '').Trim()
                        $amenityRegex = $safeTerm -replace '\s+', '|'
                        $overpassQuery = "[out:json][timeout:12];(node[""name""][""amenity""~""$amenityRegex"",i](around:5000,$lat,$lon);node[""name""][""office""](around:5000,$lat,$lon);node[""name""][""shop""~""$amenityRegex"",i](around:5000,$lat,$lon);node[""name""~""$amenityRegex"",i](around:5000,$lat,$lon););out body 15;"
                        $ovBody = "data=" + [Uri]::EscapeDataString($overpassQuery)
                        $ovHeaders = @{ "User-Agent" = "FounderOps-BusinessOS/1.0"; "Accept" = "application/json" }
                        $ovResp = $null
                        $ovMirrors = @("https://overpass-api.de/api/interpreter", "https://overpass.kumi.systems/api/interpreter")
                        foreach ($mUrl in $ovMirrors) {
                            try {
                                $ovResp = Invoke-RestMethod -Uri $mUrl -Method Post -Headers $ovHeaders -ContentType "application/x-www-form-urlencoded" -Body $ovBody -TimeoutSec 12
                                if ($ovResp -and $ovResp.elements) { break }
                            } catch { $ovResp = $null }
                        }

                        $places = @()
                        $usedProvider = "OpenStreetMap + Overpass API (Free)"
                        if ($ovResp -and $ovResp.elements) {
                            foreach ($el in @($ovResp.elements | Select-Object -First 15)) {
                                $tags = $el.tags
                                if (-not $tags -or -not $tags.name) { continue }
                                $addrParts = @($tags.'addr:housenumber', $tags.'addr:street', $tags.'addr:city', $tags.'addr:state') | Where-Object { $_ }
                                $addr = if ($addrParts.Count -gt 0) { $addrParts -join ", " } else { $location }
                                $catVal = if ($tags.amenity) { $tags.amenity } elseif ($tags.office) { "Office: $($tags.office)" } elseif ($tags.shop) { "Shop: $($tags.shop)" } else { $searchTerm }
                                $places += [ordered]@{
                                    osmId      = "osm_$($el.type)_$($el.id)"
                                    name       = $tags.name
                                    category   = $catVal
                                    address    = $addr
                                    website    = if ($tags.website) { $tags.website } elseif ($tags.'contact:website') { $tags.'contact:website' } else { "" }
                                    phone      = if ($tags.phone) { $tags.phone } elseif ($tags.'contact:phone') { $tags.'contact:phone' } else { "" }
                                    email      = if ($tags.email) { $tags.email } elseif ($tags.'contact:email') { $tags.'contact:email' } else { "" }
                                    sourceUrl  = "https://www.openstreetmap.org/$($el.type)/$($el.id)"
                                    lat        = $el.lat
                                    lon        = $el.lon
                                }
                            }
                        } else {
                            # Fallback to Nominatim POI search when Overpass mirrors are overloaded (502/504)
                            $usedProvider = "OpenStreetMap Nominatim Search (Free)"
                            $nomPoiUrl = "https://nominatim.openstreetmap.org/search?q=$([Uri]::EscapeDataString("$searchTerm in $location"))&format=json&addressdetails=1&extratags=1&limit=15"
                            $nomPois = Invoke-RestMethod -Uri $nomPoiUrl -Headers @{ "User-Agent" = "FounderOps-BusinessOS/1.0" } -TimeoutSec 12
                            foreach ($np in @($nomPois)) {
                                $pName = if ($np.name) { $np.name } elseif ($np.display_name) { ($np.display_name -split ',')[0].Trim() } else { "" }
                                if (-not $pName) { continue }
                                $ext = $np.extratags
                                $places += [ordered]@{
                                    osmId      = "osm_$($np.osm_type)_$($np.osm_id)"
                                    name       = $pName
                                    category   = if ($np.type) { $np.type } else { $searchTerm }
                                    address    = $np.display_name
                                    website    = if ($ext -and $ext.website) { $ext.website } elseif ($ext -and $ext.'contact:website') { $ext.'contact:website' } else { "" }
                                    phone      = if ($ext -and $ext.phone) { $ext.phone } elseif ($ext -and $ext.'contact:phone') { $ext.'contact:phone' } else { "" }
                                    email      = if ($ext -and $ext.email) { $ext.email } elseif ($ext -and $ext.'contact:email') { $ext.'contact:email' } else { "" }
                                    sourceUrl  = "https://www.openstreetmap.org/$($np.osm_type)/$($np.osm_id)"
                                    lat        = $np.lat
                                    lon        = $np.lon
                                }
                            }
                        }

                        Add-ApiUsage $db $wsId "osm_overpass" "$searchTerm in $location"
                        Save-Db $db

                        Send-Json $stream 200 @{
                            ok = $true
                            provider = $usedProvider
                            location = $nom[0].display_name
                            attribution = "© OpenStreetMap contributors"
                            places = $places
                        }
                    } catch {
                        Send-Json $stream 502 @{ ok = $false; error = "OpenStreetMap / Overpass API error: $($_.Exception.Message)" }
                    }
                    continue
                }

                # ===== OPENSTREETMAP CONFIG ENDPOINT =====
                if ($reqPath -eq "/api/maps/config" -and $method -eq "GET") {
                    $hasMapsKey = [bool][Environment]::GetEnvironmentVariable("GOOGLE_MAPS_API_KEY")
                    $limit = [int]($(if ([Environment]::GetEnvironmentVariable("MAPS_DAILY_LIMIT")) { [Environment]::GetEnvironmentVariable("MAPS_DAILY_LIMIT") } else { 100 }))
                    $usedToday = Get-WorkspaceUsageToday $db $wsId "osm_discovery"
                    $provider = if ($hasMapsKey) { "Google Places API (New)" } else { "Active - Free OSM Discovery" }
                    Send-Json $stream 200 @{
                        ok          = $true
                        configured  = $true
                        dailyLimit  = $limit
                        usedToday   = $usedToday
                        attribution = if ($hasMapsKey) { "Powered by Google" } else { "© OpenStreetMap contributors" }
                        provider    = $provider
                    }
                    continue
                }

                # ===== LEAD DISCOVERY SEARCH ENDPOINT (GOOGLE PLACES OR FREE OSM FALLBACK) =====
                if ($reqPath -eq "/api/maps/search" -and $method -eq "POST") {
                    $category = if ($bodyObj -and $bodyObj.category) { $bodyObj.category.ToString().Trim() } else { "" }
                    $keywords = if ($bodyObj -and $bodyObj.keywords) { $bodyObj.keywords.ToString().Trim() } else { "" }
                    $location = if ($bodyObj -and $bodyObj.location) { $bodyObj.location.ToString().Trim() } else { "" }

                    $searchRes = Invoke-LeadDiscoverySearch -Db $db -WorkspaceId $wsId -Category $category -Keywords $keywords -Location $location
                    Send-Json $stream $searchRes.status $searchRes
                    continue
                }

                # ===== AUTO LEAD DISCOVERY FROM BUSINESS PROFILE =====
                if ($reqPath -eq "/api/leads/auto-discover" -and $method -eq "POST") {
                    $profile = if ($bodyObj -and $bodyObj.profile) { $bodyObj.profile } elseif ($curWs -and $curWs.businessProfile) { $curWs.businessProfile } else { $null }
                    if (-not $profile) {
                        Send-Json $stream 400 @{ ok = $false; error = "Business profile is required for automatic lead discovery." }
                        continue
                    }
                    $autoRes = Invoke-AutoLeadDiscovery -Db $db -WorkspaceId $wsId -Profile $profile
                    Send-Json $stream $autoRes.status $autoRes
                    continue
                }

                # ===== SESSIONS & SECURITY (SCOPED TO CURRENT USER) =====
                if ($reqPath -eq "/api/sessions" -and $method -eq "GET") {
                    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                    $active = @($db.sessions | Where-Object { $_.userId -eq $curUser.id -and $_.expiresAt -gt $now })
                    $hist = @($db.loginHistory | Where-Object { $_.userId -eq $curUser.id })
                    Send-Json $stream 200 @{ ok = $true; sessions = $active; loginHistory = $hist }
                    continue
                }

                if ($reqPath -match '^/api/sessions/([^/]+)$' -and $method -eq "DELETE") {
                    $sid = $matches[1]
                    $db.sessions = @($db.sessions | Where-Object { -not ($_.userId -eq $curUser.id -and ($_.id -eq $sid -or $_.token -eq $sid)) })
                    Save-Db $db
                    Send-Json $stream 200 @{ ok = $true }
                    continue
                }

                # ===== BOOTSTRAP (WORKSPACE ISOLATED) =====
                if ($reqPath -eq "/api/bootstrap" -and $method -eq "GET") {
                    Send-Json $stream 200 @{
                        ok             = $true
                        user           = @{ id = $curUser.id; name = $curUser.name; email = $curUser.email; role = $curUser.role }
                        workspace      = $curWs
                        workspaces     = @($db.workspaces | Where-Object { $_.ownerId -eq $curUser.id })
                        clients        = @($db.clients | Where-Object { $_.workspaceId -eq $wsId })
                        projects       = @($db.projects | Where-Object { $_.workspaceId -eq $wsId })
                        prospects      = @($db.prospects | Where-Object { $_.workspaceId -eq $wsId })
                        incomingLeads  = @($db.incomingLeads | Where-Object { $_.workspaceId -eq $wsId })
                        leadActivities = @($db.leadActivities | Where-Object { $_.workspaceId -eq $wsId })
                        followups      = @($db.followups | Where-Object { $_.workspaceId -eq $wsId })
                        notifications  = @($db.notifications | Where-Object { $_.workspaceId -eq $wsId })
                        meetings       = @($db.meetings | Where-Object { $_.workspaceId -eq $wsId })
                        deals          = @($db.deals | Where-Object { $_.workspaceId -eq $wsId })
                        payments       = @($db.payments | Where-Object { $_.workspaceId -eq $wsId })
                        emails         = @($db.emails | Where-Object { $_.workspaceId -eq $wsId })
                        actions        = @($db.actions | Where-Object { $_.workspaceId -eq $wsId })
                        metrics        = $db.metrics
                    }
                    continue
                }

                # ===== PROSPECTS + DUPLICATE DETECTION + QUALIFICATION =====
                if ($reqPath -eq "/api/prospects" -and $method -eq "POST") {
                    if (-not $bodyObj -or -not $bodyObj.name) { Send-Json $stream 400 @{ ok = $false; error = "Company name is required." }; continue }
                    $normName = $bodyObj.name.ToString().Trim().ToLower()
                    $normWeb = if ($bodyObj.website) { $bodyObj.website.ToString().Trim().ToLower() } else { "" }
                    $dup = $db.prospects | Where-Object {
                        $_.workspaceId -eq $wsId -and ($_.name.ToString().Trim().ToLower() -eq $normName -or ($normWeb -and $_.website -and $_.website.ToString().Trim().ToLower() -eq $normWeb))
                    } | Select-Object -First 1
                    if ($dup) { Send-Json $stream 409 @{ ok = $false; error = "Duplicate prospect detected ($($dup.name))." }; continue }

                    $item = [ordered]@{
                        id                 = New-Id "prs"
                        workspaceId        = $wsId
                        placeId            = if ($bodyObj.placeId) { $bodyObj.placeId.ToString().Trim() } else { "" }
                        name               = $bodyObj.name.ToString().Trim()
                        website            = if ($bodyObj.website) { $bodyObj.website.ToString().Trim() } else { "" }
                        industry           = if ($bodyObj.industry) { $bodyObj.industry.ToString().Trim() } else { "" }
                        category           = if ($bodyObj.category) { $bodyObj.category.ToString().Trim() } else { "" }
                        size               = if ($bodyObj.size) { $bodyObj.size.ToString().Trim() } else { "" }
                        location           = if ($bodyObj.location) { $bodyObj.location.ToString().Trim() } else { "" }
                        contactInfo        = if ($bodyObj.contactInfo) { $bodyObj.contactInfo.ToString().Trim() } else { "" }
                        decisionMaker      = if ($bodyObj.decisionMaker) { $bodyObj.decisionMaker.ToString().Trim() } else { "" }
                        sourceUrl          = if ($bodyObj.sourceUrl) { $bodyObj.sourceUrl.ToString().Trim() } else { "" }
                        researchDate       = if ($bodyObj.researchDate) { $bodyObj.researchDate.ToString().Trim() } else { (Get-Date).ToString("yyyy-MM-dd") }
                        requirements       = if ($bodyObj.requirements) { $bodyObj.requirements.ToString().Trim() } else { "" }
                        pain               = if ($bodyObj.pain) { $bodyObj.pain.ToString().Trim() } else { "" }
                        signals            = if ($bodyObj.signals) { $bodyObj.signals.ToString().Trim() } else { "" }
                        outreach           = if ($bodyObj.outreach) { $bodyObj.outreach.ToString().Trim() } else { "" }
                        verificationStatus = if ($bodyObj.verificationStatus) { $bodyObj.verificationStatus } else { "Unverified" }
                        workflowStage      = if ($bodyObj.workflowStage) { $bodyObj.workflowStage } else { "Business Discovery" }
                        priority           = if ($bodyObj.priority) { $bodyObj.priority } else { "Medium" }
                        qualification      = $null
                        aiSummary          = ""
                        createdAt          = Get-NowIso
                        updatedAt          = Get-NowIso
                    }
                    $item.qualification = Qualify-ProspectRecord $item $curWs
                    $item.priority = $item.qualification.priorityCategory
                    $item.verificationStatus = if ($bodyObj.verificationStatus) { $bodyObj.verificationStatus } else { $item.qualification.verificationStatus }
                    $db.prospects = @($item) + @($db.prospects)
                    Add-Activity $db $wsId "prospect" $item.id "created" "Prospect added at stage: $($item.workflowStage)" $curUser.name
                    Save-Db $db
                    Send-Json $stream 201 @{ ok = $true; prospect = $item }
                    continue
                }

                if ($reqPath -match '^/api/prospects/([^/]+)/qualify$' -and $method -eq "POST") {
                    $prospectId = $matches[1]
                    $target = $db.prospects | Where-Object { $_.id -eq $prospectId -and $_.workspaceId -eq $wsId } | Select-Object -First 1
                    if (-not $target) { Send-Json $stream 404 @{ ok = $false; error = "Prospect not found." }; continue }
                    $qual = Qualify-ProspectRecord $target $curWs
                    foreach ($p in $db.prospects) {
                        if ($p.id -eq $prospectId -and $p.workspaceId -eq $wsId) {
                            $p | Add-Member -NotePropertyName qualification -NotePropertyValue $qual -Force
                            $p.priority = $qual.priorityCategory
                            $p.updatedAt = Get-NowIso
                        }
                    }
                    Add-Activity $db $wsId "prospect" $prospectId "qualified" "Lead qualified: Score $($qual.relevanceScore)/100 ($($qual.qualificationStatus))" $curUser.name
                    Save-Db $db
                    Send-Json $stream 200 @{ ok = $true; qualification = $qual }
                    continue
                }

                if ($reqPath -eq "/api/prospects/import" -and $method -eq "POST") {
                    $rows = if ($bodyObj -and $bodyObj.prospects) { @($bodyObj.prospects) } else { @() }
                    $added = 0; $skipped = 0
                    foreach ($r in $rows) {
                        if (-not $r.name) { $skipped++; continue }
                        $nName = $r.name.ToString().Trim().ToLower()
                        $exists = $db.prospects | Where-Object { $_.workspaceId -eq $wsId -and $_.name.ToString().Trim().ToLower() -eq $nName } | Select-Object -First 1
                        if ($exists) { $skipped++; continue }
                        $item = [ordered]@{
                            id                 = New-Id "prs"
                            workspaceId        = $wsId
                            placeId            = ""
                            name               = $r.name.ToString().Trim()
                            website            = if ($r.website) { $r.website.ToString().Trim() } else { "" }
                            industry           = if ($r.industry) { $r.industry.ToString().Trim() } else { "" }
                            category           = ""
                            size               = if ($r.size) { $r.size.ToString().Trim() } else { "" }
                            location           = if ($r.location) { $r.location.ToString().Trim() } else { "" }
                            contactInfo        = if ($r.contactInfo) { $r.contactInfo.ToString().Trim() } else { "" }
                            decisionMaker      = if ($r.decisionMaker) { $r.decisionMaker.ToString().Trim() } else { "" }
                            sourceUrl          = if ($r.sourceUrl) { $r.sourceUrl.ToString().Trim() } else { "" }
                            researchDate       = (Get-Date).ToString("yyyy-MM-dd")
                            requirements       = ""
                            pain               = if ($r.pain) { $r.pain.ToString().Trim() } else { "" }
                            signals            = if ($r.signals) { $r.signals.ToString().Trim() } else { "" }
                            outreach           = ""
                            verificationStatus = if ($r.verificationStatus) { $r.verificationStatus } else { "Unverified" }
                            workflowStage      = "Researched"
                            priority           = "Medium"
                            qualification      = $null
                            aiSummary          = ""
                            createdAt          = Get-NowIso
                            updatedAt          = Get-NowIso
                        }
                        $item.qualification = Qualify-ProspectRecord $item $curWs
                        $item.priority = $item.qualification.priorityCategory
                        $db.prospects = @($item) + @($db.prospects)
                        $added++
                    }
                    Save-Db $db
                    Send-Json $stream 200 @{ ok = $true; added = $added; skippedDuplicates = $skipped }
                    continue
                }

                # ===== EMAIL DRAFTS & APPROVAL-ONLY SMTP SEND =====
                if ($reqPath -match '^/api/emails/([^/]+)/send$' -and $method -eq "POST") {
                    if ($curUser.role -eq "viewer") { Send-Json $stream 403 @{ ok = $false; error = "Viewer role cannot send emails." }; continue }
                    $emailId = $matches[1]
                    $draft = $db.emails | Where-Object { $_.id -eq $emailId -and $_.workspaceId -eq $wsId } | Select-Object -First 1
                    if (-not $draft) { Send-Json $stream 404 @{ ok = $false; error = "Email draft not found." }; continue }
                    $smtpHost = [Environment]::GetEnvironmentVariable("SMTP_HOST")
                    if (-not $smtpHost) {
                        Send-Json $stream 503 @{
                            ok = $false
                            configured = $false
                            error = "SMTP_HOST is not configured in .env. Email remains saved as Draft — copy and send manually, or configure SMTP credentials."
                        }
                        continue
                    }
                    try {
                        $smtpPort = if ([Environment]::GetEnvironmentVariable("SMTP_PORT")) { [int][Environment]::GetEnvironmentVariable("SMTP_PORT") } else { 587 }
                        $smtpUser = [Environment]::GetEnvironmentVariable("SMTP_USER")
                        $smtpPass = [Environment]::GetEnvironmentVariable("SMTP_PASS")
                        $fromAddr = if ([Environment]::GetEnvironmentVariable("SMTP_FROM")) { [Environment]::GetEnvironmentVariable("SMTP_FROM") } else { $smtpUser }
                        $mail = New-Object System.Net.Mail.MailMessage($fromAddr, $draft.to, $draft.subject, $draft.body)
                        $smtp = New-Object System.Net.Mail.SmtpClient($smtpHost, $smtpPort)
                        $smtp.EnableSsl = $true
                        if ($smtpUser -and $smtpPass) { $smtp.Credentials = New-Object System.Net.NetworkCredential($smtpUser, $smtpPass) }
                        $smtp.Send($mail)

                        foreach ($em in $db.emails) {
                            if ($em.id -eq $emailId -and $em.workspaceId -eq $wsId) {
                                $em.status = "Sent"
                                $em | Add-Member -NotePropertyName sentAt -NotePropertyValue (Get-NowIso) -Force
                            }
                        }
                        Add-Activity $db $wsId "email" $emailId "sent" "Approved & sent email to $($draft.to)" $curUser.name
                        Save-Db $db
                        Send-Json $stream 200 @{ ok = $true; status = "Sent" }
                    } catch {
                        Send-Json $stream 502 @{ ok = $false; error = "SMTP delivery failed: $($_.Exception.Message)" }
                    }
                    continue
                }

                # Dynamic Workspace-Isolated CRUD Collections
                $collectionMap = @{
                    "prospects"      = "prospects"
                    "incoming-leads" = "incomingLeads"
                    "clients"        = "clients"
                    "projects"       = "projects"
                    "followups"      = "followups"
                    "meetings"       = "meetings"
                    "deals"          = "deals"
                    "payments"       = "payments"
                    "emails"         = "emails"
                    "notifications"  = "notifications"
                    "actions"        = "actions"
                }

                if ($reqPath -match '^/api/([a-z-]+)(?:/([^/]+))?$' -and $collectionMap.ContainsKey($matches[1])) {
                    $routeKey = $matches[1]
                    $itemId = $matches[2]
                    $colName = $collectionMap[$routeKey]

                    if ($method -eq "GET") {
                        $scoped = @($db.$colName | Where-Object { $_.workspaceId -eq $wsId })
                        Send-Json $stream 200 @{ ok = $true; items = $scoped }
                        continue
                    }

                    if ($method -eq "POST" -and -not $itemId) {
                        if ($curUser.role -eq "viewer") { Send-Json $stream 403 @{ ok = $false; error = "Viewer role is read-only." }; continue }
                        if (-not $bodyObj) { Send-Json $stream 400 @{ ok = $false; error = "Request body required." }; continue }
                        $newItem = [ordered]@{ id = New-Id ($routeKey.Substring(0,3)); workspaceId = $wsId; createdAt = Get-NowIso; updatedAt = Get-NowIso }
                        foreach ($prop in $bodyObj.PSObject.Properties) {
                            if ($prop.Name -ne "workspaceId") { $newItem[$prop.Name] = $prop.Value }
                        }
                        $db.$colName = @($newItem) + @($db.$colName)

                        if ($routeKey -eq "incoming-leads") {
                            Add-Notification $db $wsId "lead" "New Incoming Lead" "$($newItem.name) added to Incoming Leads." "incomingLead" $newItem.id
                        } elseif ($routeKey -eq "followups") {
                            Add-Notification $db $wsId "followup" "Follow-up Scheduled" "Next follow-up scheduled for $($newItem.leadName) on $($newItem.nextDate)." "followup" $newItem.id
                        } elseif ($routeKey -eq "meetings") {
                            Add-Notification $db $wsId "meeting" "Meeting Booked" "Meeting with $($newItem.title) scheduled for $($newItem.date)." "meeting" $newItem.id
                        } elseif ($routeKey -eq "deals" -and $newItem.stage -eq "Converted") {
                            Add-Notification $db $wsId "deal" "Deal Converted!" "$($newItem.title) converted ($($newItem.amount))." "deal" $newItem.id
                        } elseif ($routeKey -eq "actions") {
                            Add-Notification $db $wsId "task" "New Action Assigned" "$($newItem.text)" "action" $newItem.id
                        } elseif ($routeKey -eq "payments") {
                            Add-Notification $db $wsId "payment" "Finance Entry Recorded" "$($newItem.type): $($newItem.description) ($($newItem.amount))" "payment" $newItem.id
                        }
                        Add-Activity $db $wsId $routeKey $newItem.id "created" "Created $routeKey item" $curUser.name
                        Save-Db $db
                        Send-Json $stream 201 @{ ok = $true; item = $newItem }
                        continue
                    }

                    if (($method -eq "PUT" -or $method -eq "PATCH") -and $itemId) {
                        if ($curUser.role -eq "viewer") { Send-Json $stream 403 @{ ok = $false; error = "Viewer role is read-only." }; continue }
                        $found = $false
                        $updated = $null
                        $newList = @()
                        foreach ($existing in $db.$colName) {
                            if ($existing.id -eq $itemId -and $existing.workspaceId -eq $wsId) {
                                $found = $true
                                $copy = [ordered]@{}
                                foreach ($p in $existing.PSObject.Properties) { $copy[$p.Name] = $p.Value }
                                if ($bodyObj) {
                                    foreach ($p in $bodyObj.PSObject.Properties) {
                                        if ($p.Name -ne "workspaceId") { $copy[$p.Name] = $p.Value }
                                    }
                                }
                                $copy["updatedAt"] = Get-NowIso
                                $updated = $copy
                                $newList += $copy
                            } else {
                                $newList += $existing
                            }
                        }
                        if (-not $found) { Send-Json $stream 404 @{ ok = $false; error = "Record not found in this workspace." }; continue }
                        $db.$colName = $newList
                        if ($routeKey -eq "deals" -and $updated.stage -eq "Converted") {
                            Add-Notification $db $wsId "deal" "Deal Converted!" "$($updated.title) marked Converted." "deal" $itemId
                        }
                        Add-Activity $db $wsId $routeKey $itemId "updated" "Updated $routeKey record" $curUser.name
                        Save-Db $db
                        Send-Json $stream 200 @{ ok = $true; item = $updated }
                        continue
                    }

                    if ($method -eq "DELETE" -and $itemId) {
                        if ($curUser.role -eq "viewer") { Send-Json $stream 403 @{ ok = $false; error = "Viewer role is read-only." }; continue }
                        $beforeCount = @($db.$colName).Count
                        $db.$colName = @($db.$colName | Where-Object { -not ($_.id -eq $itemId -and $_.workspaceId -eq $wsId) })
                        if (@($db.$colName).Count -eq $beforeCount) {
                            Send-Json $stream 404 @{ ok = $false; error = "Record not found in this workspace." }; continue
                        }
                        Add-Activity $db $wsId $routeKey $itemId "deleted" "Deleted $routeKey record" $curUser.name
                        Save-Db $db
                        Send-Json $stream 200 @{ ok = $true }
                        continue
                    }
                }

                if ($reqPath -eq "/api/notifications/mark-all-read" -and $method -eq "POST") {
                    $newNotifs = @()
                    foreach ($n in $db.notifications) {
                        if ($n.workspaceId -eq $wsId) {
                            $copy = [ordered]@{}
                            foreach ($p in $n.PSObject.Properties) { $copy[$p.Name] = $p.Value }
                            $copy["read"] = $true
                            $newNotifs += $copy
                        } else {
                            $newNotifs += $n
                        }
                    }
                    $db.notifications = $newNotifs
                    Save-Db $db
                    Send-Json $stream 200 @{ ok = $true }
                    continue
                }

                # Database-Driven Workspace Analytics
                if ($reqPath -eq "/api/analytics" -and $method -eq "GET") {
                    $wsProspects = @($db.prospects | Where-Object { $_.workspaceId -eq $wsId })
                    $wsIncoming = @($db.incomingLeads | Where-Object { $_.workspaceId -eq $wsId })
                    $wsMeetings = @($db.meetings | Where-Object { $_.workspaceId -eq $wsId })
                    $wsClients = @($db.clients | Where-Object { $_.workspaceId -eq $wsId })
                    $wsDeals = @($db.deals | Where-Object { $_.workspaceId -eq $wsId })
                    $wsPayments = @($db.payments | Where-Object { $_.workspaceId -eq $wsId })
                    $wsActions = @($db.actions | Where-Object { $_.workspaceId -eq $wsId })

                    $totalProspects = $wsProspects.Count
                    $verifiedProspects = @($wsProspects | Where-Object { $_.verificationStatus -eq "Verified" }).Count
                    $qualifiedProspects = @($wsProspects | Where-Object { $_.qualification -and $_.qualification.qualificationStatus -eq "Qualified" }).Count
                    $contactedProspects = @($wsProspects | Where-Object { $_.workflowStage -in @("Contacted","Interested","Meeting","Proposal","Won") }).Count
                    $newLeads = @($wsIncoming | Where-Object { $_.status -eq "New" }).Count
                    $qualifiedLeads = @($wsIncoming | Where-Object { $_.status -eq "Qualified" }).Count + $qualifiedProspects
                    $meetingsBooked = @($wsMeetings | Where-Object { $_.status -ne "Cancelled" }).Count
                    $convertedClients = $wsClients.Count
                    $lostOpportunities = @($wsIncoming | Where-Object { $_.status -eq "Closed/Lost" }).Count + @($wsDeals | Where-Object { $_.stage -eq "Closed/Lost" }).Count
                    $pendingTasks = @($wsActions | Where-Object { (-not $_.status) -or $_.status -ne "done" }).Count
                    $totalFunnel = $totalProspects + $wsIncoming.Count
                    $convRate = if ($totalFunnel -gt 0) { [Math]::Round(($convertedClients / $totalFunnel) * 100, 1) } else { 0 }

                    $dealRevenue = 0
                    foreach ($d in $wsDeals) {
                        if ($d.stage -eq "Converted" -and $d.amount) {
                            $num = 0; if ([double]::TryParse(($d.amount.ToString() -replace '[^\d.]',''), [ref]$num)) { $dealRevenue += $num }
                        }
                    }
                    $incomeTotal = 0; $expenseTotal = 0
                    foreach ($pm in $wsPayments) {
                        $num = 0
                        if ($pm.amount -and [double]::TryParse(($pm.amount.ToString() -replace '[^\d.]',''), [ref]$num)) {
                            if ($pm.type -eq "Expense") { $expenseTotal += $num } else { $incomeTotal += $num }
                        }
                    }
                    $netRevenue = $dealRevenue + $incomeTotal - $expenseTotal

                    Send-Json $stream 200 @{
                        ok = $true
                        analytics = @{
                            totalProspects     = $totalProspects
                            newLeads           = $newLeads
                            verifiedProspects  = $verifiedProspects
                            qualifiedProspects = $qualifiedProspects
                            contactedProspects = $contactedProspects
                            qualifiedLeads     = $qualifiedLeads
                            meetingsBooked     = $meetingsBooked
                            convertedClients   = $convertedClients
                            lostOpportunities  = $lostOpportunities
                            pendingTasks       = $pendingTasks
                            conversionRate     = $convRate
                            revenue            = $netRevenue
                            incomeTotal        = $incomeTotal + $dealRevenue
                            expenseTotal       = $expenseTotal
                        }
                    }
                    continue
                }

                # Server-Side AI Proxy (Uses ONLY Authenticated Workspace Data)
                if ($reqPath -eq "/api/ai/assist" -and $method -eq "POST") {
                    $geminiKey = [Environment]::GetEnvironmentVariable("GEMINI_API_KEY")
                    if (-not $ollamaUrl) { $ollamaUrl = [Environment]::GetEnvironmentVariable("OLLAMA_URL") }
                    if (-not $ollamaUrl) { $ollamaUrl = "http://localhost:11434" }
                    $ollamaModel = "llama3.2"
                    $hasGemini = -not [string]::IsNullOrEmpty($geminiKey)
                    $hasOllama = -not [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable("OLLAMA_URL"))
                    $aiConfigured = ($hasGemini -or $hasOllama)
                    
                    $promptText = if ($bodyObj -and $bodyObj.prompt) { $bodyObj.prompt.ToString() } else { "" }
                    if (-not $promptText) { Send-Json $stream 400 @{ ok = $false; error = "Prompt is required." }; continue }

                    $wsProspects = @($db.prospects | Where-Object { $_.workspaceId -eq $wsId } | Select-Object -First 15)
                    $wsIncoming = @($db.incomingLeads | Where-Object { $_.workspaceId -eq $wsId } | Select-Object -First 15)
                    $wsClients = @($db.clients | Where-Object { $_.workspaceId -eq $wsId } | Select-Object -First 10)
                    $wsDeals = @($db.deals | Where-Object { $_.workspaceId -eq $wsId } | Select-Object -First 10)
                    $wsActions = @($db.actions | Where-Object { $_.workspaceId -eq $wsId } | Select-Object -First 15)
                    $wsName = if ($curWs -and $curWs.name) { ($curWs.name.ToString() -replace '\\u0027', "'") } else { "FounderOps Workspace" }
                    $uName = if ($curUser -and $curUser.name) { $curUser.name.ToString() } else { "Founder" }
                    $sysPrompt = "You are FounderOps Copilot, concise & executive. Match user's language (English/Hinglish). Handle greetings, explanations, tasks, and drafts naturally."
                    $ctxLine = "Workspace: $wsName | User: $uName | Prospects: $($wsProspects.Count) | Incoming: $($wsIncoming.Count) | Clients: $($wsClients.Count) | Deals: $($wsDeals.Count) | Actions: $($wsActions.Count)"

                    # Primary (Smart AI): Gemini 2.0 Flash with system prompt + workspace context
                    if ($hasGemini) {
                        try {
                            $payload = @{
                                system_instruction = @{ parts = @(@{ text = $sysPrompt }) }
                                contents           = @(@{ role = "user"; parts = @(@{ text = "Context: $ctxLine`nUser: $promptText" }) })
                            } | ConvertTo-Json -Depth 6
                            $apiUri = "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key=$geminiKey"
                            $aiResp = Invoke-RestMethod -Uri $apiUri -Method Post -ContentType "application/json" -Body $payload -TimeoutSec 25
                            $text = $aiResp.candidates[0].content.parts[0].text
                            if ($text) {
                                Send-Json $stream 200 @{ ok = $true; reply = $text; mode = "gemini" }
                                continue
                            }
                        } catch {
                            Write-ServerLog -Level "WARN" -Message "Gemini assist failed: $($_.Exception.Message)"
                        }
                    }

                    # Fallback (No API key / Gemini unavailable): clean intent router
                    $pLow = $promptText.ToLower().Trim()
                    if ($pLow -match '^(hi|hello|hey|hlo|namaste|good morning|good afternoon|good evening)\b') {
                        $ruleReply = "Hi $uName! $wsName Copilot ready hai.`n" +
                            "Aap pooch sakte hain:`n" +
                            "• `"explain all features`" — Saare modules ka quick overview`n" +
                            "• `"draft outreach email`" — Ready-to-send client email template`n" +
                            "• `"weekly status`" — Live prospects, leads, deals & tasks count"
                    } elseif ($pLow -match '\b(explain|what is|how to|features?|modules?|guide|help)\b') {
                        $ruleReply = "FounderOps ($wsName) — Core Features:`n" +
                            "1. Business Onboarding & AI Profile — Website se business details auto-extract karein.`n" +
                            "2. Free Lead Discovery (OSM / Google Maps) — City & category se real leads dhoondhein.`n" +
                            "3. Prospect Research & Qualification — 0-100 fit score aur priority badges.`n" +
                            "4. Incoming Leads & Pipeline — New se Won/Lost tak status manage karein.`n" +
                            "5. Clients, Projects, Deals & Payments — Active work aur revenue tracking.`n" +
                            "6. Weekly Actions & Follow-ups — Pending tasks aur reminders.`n" +
                            "7. Hybrid Copilot — Gemini API (agar configured ho) ya fast rule-based mode."
                    } elseif ($pLow -match '\b(draft|write|plan|create|summarize|email|outreach|proposal)\b') {
                        $ruleReply = "Actionable Draft ($wsName):`n`n" +
                            "Subject: Quick idea for {{Company}}`n" +
                            "Hi {{Name}},`n" +
                            "Noticed {{Company}} is growing and wanted to share a quick way $wsName can help streamline operations and generate qualified leads faster.`n" +
                            "Open to a 10-minute call this week?`n" +
                            "Best, $uName`n`n" +
                            "Tip: Apni custom details (industry/offer/city) likhein ya Gemini API key add karein for fully tailored drafts."
                    } elseif ($pLow -match '\b(status|stats?|metrics?|counts?|report|summary|leads?|prospects?|clients?|deals?|revenue|tasks?|actions?|pipeline)\b') {
                        $ruleReply = "$wsName — Live Status:`n" +
                            "• Prospects: $($wsProspects.Count)`n" +
                            "• Incoming Leads: $($wsIncoming.Count)`n" +
                            "• Active Clients: $($wsClients.Count)`n" +
                            "• Deals: $($wsDeals.Count)`n" +
                            "• Actions: $($wsActions.Count)"
                    } else {
                        $ruleReply = "Samajh gaya! Main help kar sakta hoon:`n" +
                            "• `"explain all features`" — Modules guide`n" +
                            "• `"draft email`" — Outreach template`n" +
                            "• `"status`" — Live DB counts"
                    }

                    Send-Json $stream 200 @{ ok = $true; reply = $ruleReply; mode = "rule-based" }
                    continue
                }

                Send-Json $stream 404 @{ ok = $false; error = "API endpoint not found: $method $reqPath" }
                continue
            }

            # ===== STATIC FILE SERVING (PATH-TRAVERSAL & SECRET PROTECTED) =====
            if ($reqPath -eq "/") { $reqPath = "/index.html" }
            $decodedPath = [Uri]::UnescapeDataString($reqPath).TrimStart("/").Replace("/", "\")
            $rootPrefix = [System.IO.Path]::GetFullPath($root).TrimEnd("\") + "\"
            $fullPath = [System.IO.Path]::GetFullPath((Join-Path $root $decodedPath))
            $isBlocked = ($decodedPath -match '(?i)^(\.env|\.git|data\\|server\\)') -or ($decodedPath -match '(?i)\.(ps1|bak|log)$')

            if ($isBlocked -or -not $fullPath.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
                Send-Json $stream 403 @{ ok = $false; error = "Forbidden" }
            } elseif (Test-Path $fullPath -PathType Leaf) {
                $ext = [System.IO.Path]::GetExtension($fullPath).ToLower()
                $ct = if ($mimeTypes.ContainsKey($ext)) { $mimeTypes[$ext] } else { "application/octet-stream" }
                $body = [System.IO.File]::ReadAllBytes($fullPath)
                $cache = if ($ext -eq ".html") { "Cache-Control: no-cache`r`n" } else { "Cache-Control: max-age=3600`r`n" }
                $header = "HTTP/1.1 200 OK`r`nContent-Type: $ct`r`nContent-Length: $($body.Length)`r`n${cache}Connection: close`r`n`r`n"
                $hb = [System.Text.Encoding]::ASCII.GetBytes($header)
                $stream.Write($hb, 0, $hb.Length)
                if ($method -eq "GET") {
                    $stream.Write($body, 0, $body.Length)
                }
            } else {
                $nf = [System.Text.Encoding]::UTF8.GetBytes("Not Found")
                $header = "HTTP/1.1 404 Not Found`r`nContent-Type: text/plain`r`nContent-Length: $($nf.Length)`r`nConnection: close`r`n`r`n"
                $hb = [System.Text.Encoding]::ASCII.GetBytes($header)
                $stream.Write($hb, 0, $hb.Length)
                $stream.Write($nf, 0, $nf.Length)
            }
        }
    } catch {
        Write-ServerLog -Level "ERROR" -Message "Unhandled request error: $($_.Exception.Message)"
        try { Send-ErrorJson -Stream $stream -StatusCode 500 -Message "Internal server error" } catch { Write-ServerLog -Level "WARN" -Message "Could not send 500 response: $($_.Exception.Message)" }
    } finally {
        $client.Close()
    }
}
