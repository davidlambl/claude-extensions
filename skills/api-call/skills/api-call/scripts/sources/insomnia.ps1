<#
.SYNOPSIS
Sends one GET the way an Insomnia collection would and prints the exchange as JSON: the api-call record.

.DESCRIPTION
Reads Insomnia's local data, read-only:
  - the global environment named -Environment ("Name", or "Name/Sub-environment") for the base URL and variables
  - the collection named -Collection for the auth on its top-level folder (API key or bearer), that folder's own
    environment, which Insomnia lays over the global one, that folder's headers, and the client certificate the
    collection holds for the request's host
Each is chosen by its exact name, compared ordinal once both are composed (NFC), so that letter case and every character
count, and so is a folder named with -Folder. When none has the name, the error names those that differ from it only in
letter case, else only in letter case or in characters it shows as escapes, else the closest: three at most. It never
chooses one.

Insomnia 13.5 and later store a folder's API key and bearer token, and a client certificate's file and passphrase,
encrypted, as text that starts with enc:insomnia:. This script decrypts none of it. Where one of those is encrypted it
takes the same thing from its caller: -AuthName for the API key's name, -AuthVar for the variable that holds the key's
value or the bearer token, -CertFile for the certificate (a .pfx or .p12 file) and -CertPassFile for a text file that
holds its passphrase. Without them it stops before anything is sent and names the one to pass. One that Insomnia
stores as plain text is used as stored, whatever the caller passes. Any other value stored encrypted stops the call.

Secrets stay in this process. A secret is a value in a credential position: the API key's value (in a header, a query
parameter or a cookie), the bearer token, a header value the folder templates (save for the standard headers that
never carry a credential, such as Accept or Content-Type: see $plainHeaders), a password in the base URL's userinfo
(templated or typed), or its user when it has no password (https://TOKEN@host, as a service such as GitHub takes a
token for the user), and the basic token sent from the userinfo, and a client certificate's passphrase; each together
with every value substituted into it, at any depth. The JSON it prints shows each of them as ********, and a client
certificate by file name only. The rest is configuration, shown as resolved and never a reason to refuse: the base
URL's scheme, host, port and path, header names, the API key's name, the bearer prefix, the base URL's user beside a
password, and the environment, collection and folder names. A secret that is also part of that configuration or of the
path typed, as a tenant id sent in a templated header and named in the base URL is, shows there as ********. The
script refuses to print if any secret would appear in its output, in its own letter case, in any form a response could
carry it back in: as is, without surrounding whitespace, percent-encoded, JSON-escaped, or as HTML character
references. A secret encoded twice over is not looked for. An API key or a bearer token that resolves to an empty value
stops the call before anything is sent, with a message that quotes no value; an empty password in the base URL is
sent, and its user is then the credential. When the base URL holds an @ after its scheme, a failure to build the URL or
to send the request is reported in words that quote no part of the URL or its host.
Variable names are case-sensitive, as in Insomnia; only the default base URL variable, baseUrl, falls back to the one
variable whose name matches it in another letter case. A value may resolve to at most 65536 characters. A redirect is
recorded as the response, never followed, so a key is sent only to the host the collection named.

.EXAMPLE
pwsh -NoProfile -File insomnia.ps1 -Environment "My API - Test" -Collection "My API" -Path /api/items/42
#>
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(Mandatory)][string]$Collection,
    [Parameter(Mandatory)][string]$Path,
    [string]$Folder,
    [string]$BaseUrlVar = 'baseUrl',
    [string]$InsomniaDir,
    [int]$TimeoutSec = 60,
    [string]$AuthName,
    [string]$AuthVar,
    [string]$CertFile,
    [string]$CertPassFile
)
$ErrorActionPreference = 'Stop'
$secrets = [Collections.Generic.List[string]]::new()

# Output leaves as UTF-8 whatever the console's code page (on Windows an OEM one such as 437), since call.py reads
# UTF-8. The record is ASCII anyway (ConvertTo-Json escapes the rest); an error message may not be.
function Write-Out([bool]$toError, [string]$text) {
    $redirected = if ($toError) { [Console]::IsErrorRedirected } else { [Console]::IsOutputRedirected }
    if (-not $redirected) {
        if ($toError) { [Console]::Error.WriteLine($text) } else { [Console]::Out.WriteLine($text) }
        return
    }
    $stream = if ($toError) { [Console]::OpenStandardError() } else { [Console]::OpenStandardOutput() }
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($text + "`n")
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Flush()
}

# JSON string escapes decoded: \uXXXX, \/, \" and the rest, as any JSON reader of the record decodes them.
function ConvertFrom-JsonEscapes([string]$text) {
    if ($text.IndexOf([char]'\') -lt 0) { return $text }
    return [regex]::Replace($text, '\\(?:u([0-9A-Fa-f]{4})|(["\\/bfnrt]))', {
            param($m)
            if ($m.Groups[1].Success) { return [string][char][Convert]::ToInt32($m.Groups[1].Value, 16) }
            switch -CaseSensitive ($m.Groups[2].Value) { 'b' { "`b" } 'f' { "`f" } 'n' { "`n" } 'r' { "`r" } 't' { "`t" } default { $_ } }
        })
}

# Every HTML5 named reference that stands for ASCII, as Python's html.entities.html5 lists them, with what it stands
# for. Names are case-sensitive: &AMP; is &, but &Colon; is not a colon. The eight without a ; are the legacy ones,
# which a reader decodes without it.
$htmlNames = & {
    $t = [Collections.Hashtable]::new([StringComparer]::Ordinal)
    $pairs = @('Tab;', "`t", 'NewLine;', "`n", 'excl;', '!', 'QUOT', '"', 'QUOT;', '"', 'quot', '"', 'quot;', '"',
        'num;', '#', 'dollar;', '$', 'percnt;', '%', 'AMP', '&', 'AMP;', '&', 'amp', '&', 'amp;', '&', 'apos;', "'",
        'lpar;', '(', 'rpar;', ')', 'ast;', '*', 'midast;', '*', 'plus;', '+', 'comma;', ',', 'period;', '.', 'sol;', '/',
        'colon;', ':', 'semi;', ';', 'LT', '<', 'LT;', '<', 'lt', '<', 'lt;', '<', 'equals;', '=', 'GT', '>', 'GT;', '>',
        'gt', '>', 'gt;', '>', 'quest;', '?', 'commat;', '@', 'lbrack;', '[', 'lsqb;', '[', 'bsol;', '\', 'rbrack;', ']',
        'rsqb;', ']', 'Hat;', '^', 'UnderBar;', '_', 'lowbar;', '_', 'DiacriticalGrave;', '`', 'grave;', '`',
        'fjlig;', 'fj', 'lbrace;', '{', 'lcub;', '{', 'VerticalLine;', '|', 'verbar;', '|', 'vert;', '|', 'rbrace;', '}',
        'rcub;', '}')
    for ($i = 0; $i -lt $pairs.Count; $i += 2) { $t[$pairs[$i]] = $pairs[$i + 1] }
    $t
}

# HTML character references decoded as Python's html.unescape reads them: &#70; and &#x46; with the ; optional and
# any number of leading zeros; every named reference that stands for ASCII (see $htmlNames), a legacy one also with
# no ; and at the start of a longer name, as &ampx reads &x; and the rest of the HTML 4 set, such as &eacute;, as
# .NET's WebUtility decodes it. A code point out of range reads as U+FFFD.
function ConvertFrom-HtmlReferences([string]$text) {
    if ($text.IndexOf([char]'&') -lt 0) { return $text }
    return [regex]::Replace($text, '&(?:#([0-9]+);?|#[xX]([0-9A-Fa-f]+);?|([A-Za-z][A-Za-z0-9]{0,31})(;?))', {
            param($m)
            if ($m.Groups[1].Success -or $m.Groups[2].Success) {
                $digits = ($m.Groups[1].Value + $m.Groups[2].Value).TrimStart('0')
                $n = if (-not $digits -or $digits.Length -gt 8) { -1 } elseif ($m.Groups[1].Success) { [long]$digits } else { [Convert]::ToInt64($digits, 16) }
                if ($n -le 0 -or $n -gt 0x10FFFF -or ($n -ge 0xD800 -and $n -le 0xDFFF)) { return [string][char]0xFFFD }
                return [char]::ConvertFromUtf32([int]$n)
            }
            $name = $m.Groups[3].Value; $semi = $m.Groups[4].Value
            if ($semi) {
                if ($htmlNames.ContainsKey("$name;")) { return $htmlNames["$name;"] }
                $decoded = [Net.WebUtility]::HtmlDecode($m.Value)
                if ($decoded -cne $m.Value) { return $decoded }
            }
            foreach ($legacy in 'QUOT', 'quot', 'AMP', 'amp', 'LT', 'lt', 'GT', 'gt') {
                if ($name.StartsWith($legacy, [StringComparison]::Ordinal)) { return $htmlNames[$legacy] + $name.Substring($legacy.Length) + $semi }
            }
            return $m.Value
        })
}

# The ways a text can be read, each one layer of encoding deep: as is and with its JSON escapes decoded, each of those
# also percent-decoded (with a + read as a space or not) or with its HTML character references decoded; and a
# percent-decoded reading with its JSON escapes decoded, as in a Location whose \u escapes .NET re-encoded as %5Cu.
function Get-Readings([string]$text) {
    $readings = [Collections.Generic.List[string]]::new()
    foreach ($t in @($text, (ConvertFrom-JsonEscapes $text))) {
        $u = [Uri]::UnescapeDataString($t)
        foreach ($r in @($t, $u, [Uri]::UnescapeDataString($t.Replace('+', ' ')), (ConvertFrom-JsonEscapes $u), (ConvertFrom-HtmlReferences $t))) {
            if (-not $readings.Contains($r)) { $readings.Add($r) }
        }
    }
    return , $readings
}

# The forms of a secret looked for: as resolved, and without the whitespace HTTP strips from around a header value.
# A value under six characters is too short to tell from ordinary text, and is not checked for.
function Get-SecretForms($list) {
    $forms = [Collections.Generic.List[string]]::new()
    foreach ($s in $list) {
        if (-not $s) { continue }
        foreach ($f in @($s, $s.Trim())) { if ($f.Length -ge 6 -and -not $forms.Contains($f)) { $forms.Add($f) } }
    }
    return , $forms
}

# True when any secret shows in any reading of any of the texts, in its own letter case. A secret is a credential's
# value, which a server echoes as it was sent; the parts a server echoes case-folded (header names, a host) are not
# secrets, so another letter case is another text.
function Test-Exposed($texts, $list) {
    $forms = Get-SecretForms $list
    if ($forms.Count -eq 0) { return $false }
    foreach ($t in $texts) {
        if (-not $t) { continue }
        foreach ($r in (Get-Readings ([string]$t))) {
            foreach ($f in $forms) { if ($r.Contains($f, [StringComparison]::Ordinal)) { return $true } }
        }
    }
    return $false
}

# An error message with every secret masked, as is, trimmed and percent-encoded (in upper- or lower-case hex); withheld
# whole if one still shows.
function Hide-Secrets([string]$text, $list) {
    foreach ($s in @($list | Where-Object { $_ } | Sort-Object Length -Descending)) {
        foreach ($f in @($s.Trim(), $s)) {
            if (-not $f) { continue }
            $e = [Uri]::EscapeDataString($f)
            $lower = [regex]::Replace($e, '%[0-9A-F]{2}', { param($m) $m.Value.ToLowerInvariant() })
            foreach ($form in @($f, $e, $e.Replace('%20', '+'), $lower, $lower.Replace('%20', '+'))) {
                $text = $text.Replace($form, '********', [StringComparison]::Ordinal)
            }
        }
    }
    if (Test-Exposed @($text) $list) { return 'the error message would have shown a secret, so it is withheld' }
    return $text
}

# A text the record shows that is built from configuration and the path typed, never from a response (the url, the
# path and the auth's description), with each form of a secret the check looks for (see Get-SecretForms) masked, the
# longest first: as is, percent-encoded in upper- or lower-case hex, and as .NET writes it in a URL, which leaves more
# characters as they are and decodes the unreserved ones. A value that is both a credential and a part of the base URL
# or the path then shows as ******** there, instead of stopping every call; a response that echoes it is still refused.
# A form .NET reshapes (a \ turned to /, a dot segment dropped) reads as another text, and is not masked.
function Hide-SecretForms([string]$text, $list) {
    if (-not $text) { return $text }
    $masked = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($f in (Get-SecretForms $list)) {
        $e = [Uri]::EscapeDataString($f)
        $inUrl = $null
        try { $inUrl = [Uri]::new('https://h/' + $f).AbsoluteUri.Substring('https://h/'.Length) } catch { $inUrl = $null }
        if ($inUrl -and [Uri]::UnescapeDataString($inUrl) -cne [Uri]::UnescapeDataString($f)) { $inUrl = $null }
        foreach ($form in @($f, $e, [regex]::Replace($e, '%[0-9A-F]{2}', { param($m) $m.Value.ToLowerInvariant() }), $inUrl)) {
            if ($form) { [void]$masked.Add($form) }
        }
    }
    foreach ($form in @($masked | Sort-Object Length -Descending)) { $text = $text.Replace($form, '********', [StringComparison]::Ordinal) }
    return $text
}

# Any error ends the script with its message alone, plain and with every secret masked, instead of PowerShell's
# formatted error view.
trap {
    $text = [string]$_.Exception.Message
    try { $text = Hide-Secrets $text $secrets } catch { $text = 'the insomnia source failed, and its error message could not be checked for secrets' }
    try { Write-Out $true $text } catch { [Console]::Error.WriteLine($text) }
    exit 1
}

if (-not $InsomniaDir) {
    $InsomniaDir = if ($env:INSOMNIA_DATA) { $env:INSOMNIA_DATA }
    elseif ($IsWindows) { Join-Path $env:APPDATA 'Insomnia' }
    elseif ($IsMacOS) { Join-Path $HOME 'Library/Application Support/Insomnia' }
    else { Join-Path $HOME '.config/Insomnia' }
}
# A folder that is not there, or is not Insomnia's, would otherwise read as one with no environments or collections.
$hint = "set INSOMNIA_DATA to the folder that holds insomnia.Workspace.db (in Git Bash with MSYS_NO_PATHCONV=1, write it as C:/Users/..., since /c/Users/... is not converted)"
if (-not (Test-Path -LiteralPath $InsomniaDir -PathType Container)) {
    throw "there is no Insomnia data folder at '$InsomniaDir': $hint"
}
if (-not (Test-Path -LiteralPath (Join-Path $InsomniaDir 'insomnia.Workspace.db') -PathType Leaf)) {
    throw "'$InsomniaDir' holds no insomnia.Workspace.db, so it is not Insomnia's data folder: $hint"
}

# A JSON value as dictionaries, arrays and plain values. System.Text.Json reads strings as strings: ConvertFrom-Json
# on PowerShell 7.4 turns an ISO date in one into a DateTime, which then renders in another format and time zone. An
# object keeps its keys in the file's order, as Insomnia's Object.keys does, and case-sensitive.
function ConvertFrom-JsonElement([Text.Json.JsonElement]$e) {
    switch ($e.ValueKind.ToString()) {
        'Object' {
            $h = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            foreach ($p in $e.EnumerateObject()) { $h[$p.Name] = ConvertFrom-JsonElement $p.Value }
            return $h
        }
        'Array' { return , @(foreach ($i in $e.EnumerateArray()) { , (ConvertFrom-JsonElement $i) }) }
        'String' { return $e.GetString() }
        'Number' { $n = 0L; if ($e.TryGetInt64([ref]$n)) { return $n }; return $e.GetDouble() }
        'True' { return $true }
        'False' { return $false }
        default { return $null }
    }
}

# Insomnia keeps NeDB files: one JSON document per line, the last line for an _id wins, $$deleted marks a removal.
function Read-InsomniaDb([string]$name) {
    $docs = @{}
    $file = Join-Path $InsomniaDir $name
    if (-not (Test-Path $file)) { return $docs }
    foreach ($line in [IO.File]::ReadAllLines($file)) {
        if (-not $line.Trim()) { continue }
        $parsed = [Text.Json.JsonDocument]::Parse($line)
        try { $d = ConvertFrom-JsonElement $parsed.RootElement } finally { $parsed.Dispose() }
        if ($d -isnot [Collections.IDictionary] -or -not $d.Contains('_id')) { continue }
        if ($d['$$deleted']) { $docs.Remove($d['_id']) } else { $docs[$d['_id']] = $d }
    }
    return $docs
}

# A variable's value as Insomnia's template engine renders it: true, not True; nothing for null.
function Format-Value($v) {
    if ($null -eq $v) { return '' }
    if ($v -is [bool]) { return $(if ($v) { 'true' } else { 'false' }) }
    if ($v -is [double]) { return $v.ToString('R', [Globalization.CultureInfo]::InvariantCulture) }
    if ($v -is [Collections.IDictionary]) { return '[object Object]' }
    if ($v -is [Array]) { return (@(foreach ($i in $v) { Format-Value $i }) -join ',') }
    return [string]$v
}

# Insomnia 13.5 and later store some values encrypted: a folder's API key and bearer token, a client certificate's
# file and passphrase. Such a value is text that starts with this prefix. Nothing here decrypts one. The caller gives
# the API key, the token and the certificate another way (see the parameters); any other stops the call, so that
# ciphertext is never sent in a value's place.
function Test-Encrypted([string]$text) { return $text.StartsWith('enc:insomnia:', [StringComparison]::Ordinal) }

function Get-EncryptedError([string]$holder) {
    if ($holder) { return "variable '$holder' in '$Environment' is stored encrypted by Insomnia, so it cannot be read here" }
    return "a value in '$Environment' or '$Collection' is stored encrypted by Insomnia, so it cannot be read here"
}

# {{ name }}, {{ _.name }} and {{ _['name'] }} only; Nunjucks tags such as {% response %} are not supported.
$templateRx = '\{\{\s*(?:_\.([A-Za-z0-9_\-]+)|_\[\s*[''"]([^''"]+)[''"]\s*\]|([A-Za-z0-9_\-]+))\s*\}\}'
# Variable names are case-sensitive, as in Insomnia: apiKey and APIKEY are two variables.
$vars = [Collections.Hashtable]::new([StringComparer]::Ordinal)
# A value that extends its own variable, as token = {{ token }}-v2 does, is resolved as its layer is laid (see
# Add-Layer); its resolution is kept here by the variable's name.
$extended = [Collections.Hashtable]::new([StringComparer]::Ordinal)
# Every other variable's resolution, made once and reused, so that a value naming another many times over cannot make
# the work grow with each layer of nesting. It is emptied whenever a variable changes.
$resolved = [Collections.Hashtable]::new([StringComparer]::Ordinal)
# How many characters a resolved value may run to, as in the Postman source.
$longest = 65536

function Get-TemplateName($m) {
    return @($m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value) | Where-Object { $_ } | Select-Object -First 1
}

function Get-NestingError([string]$holder) { return "variable '$holder' in '$Environment' nests templates more than five deep, or refers to itself" }

function Get-LengthError([string]$holder) {
    if ($holder) { return "variable '$holder' in '$Environment' resolves to more than $longest characters" }
    return "a value in '$Environment' or '$Collection' resolves to more than $longest characters"
}

# A variable's resolution, read at $depth: its extension if it has one, else the one made before, else made now.
function Get-Variable([string]$name, [string]$holder, [int]$depth) {
    $r = if ($extended.ContainsKey($name)) { $extended[$name] } elseif ($resolved.ContainsKey($name)) { $resolved[$name] } else { $null }
    if ($null -eq $r) {
        $r = Resolve-Template (Format-Value $vars[$name]) $holder $depth
        $resolved[$name] = $r
    } elseif ($depth + $r.Height -gt 5) { throw (Get-NestingError $holder) }
    return $r
}

# A text with its templates resolved, as a hashtable:
#   Value   the text as sent
#   Parts   every value substituted into the text at any depth: each variable's value fully resolved, and the values
#           substituted into that variable's own value, and so on down
#   Subs    each value substituted into this text itself: where it starts in Value, and its own resolution (R)
#   Height  how many layers of variables lie beneath the text
# $holder names the variable whose value the text is, if it is one. A name inside a variable's value is part of that
# value, which may be a secret, so an error names the holder instead.
function Resolve-Template([string]$text, [string]$holder, [int]$depth) {
    if ($depth -gt 5) { throw (Get-NestingError $holder) }
    if (Test-Encrypted $text) { throw (Get-EncryptedError $holder) }
    $parts = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $subs = [Collections.Generic.List[object]]::new()
    $value = [Text.StringBuilder]::new()
    $height = 0
    $at = 0
    foreach ($m in [regex]::Matches($text, $templateRx)) {
        [void]$value.Append($text, $at, $m.Index - $at); $at = $m.Index + $m.Length
        $name = Get-TemplateName $m
        if (-not $vars.ContainsKey($name)) {
            if ($holder) { throw "variable '$holder' in '$Environment' names a variable that is not there" }
            throw "variable '$name' is not in environment '$Environment'"
        }
        $r = Get-Variable $name $(if ($holder) { $holder } else { $name }) ($depth + 1)
        if ($r.Height + 1 -gt $height) { $height = $r.Height + 1 }
        if ($r.Value.Length -gt 0) {
            $subs.Add(@{ Start = $value.Length; R = $r })
            [void]$value.Append($r.Value)
            [void]$parts.Add($r.Value); $parts.UnionWith($r.Parts)
        }
        if ($value.Length -gt $longest) { throw (Get-LengthError $holder) }
    }
    [void]$value.Append($text, $at, $text.Length - $at)
    if ($value.Length -gt $longest) { throw (Get-LengthError $holder) }
    $v = $value.ToString()
    if ($v -match '\{\{|\{%') { throw "a value in '$Environment' or '$Collection' uses a template this script cannot resolve" }
    return @{ Value = $v; Parts = $parts; Subs = $subs; Height = $height }
}

# A secret's resolved value, with it and every part substituted into it registered as secrets.
function Resolve-Secret([string]$text) {
    $r = Resolve-Template $text
    $secrets.Add($r.Value)
    $secrets.AddRange($r.Parts)
    return $r.Value
}

# The resolved value of the variable the caller names with $option, with it and every part substituted into it
# registered as secrets. It stands in for an API key's value or a bearer token that Insomnia stores encrypted.
function Resolve-SecretVariable([string]$name, [string]$option) {
    if (-not $vars.ContainsKey($name)) { throw "$option names '$name', which is not a variable in environment '$Environment'" }
    $r = Get-Variable $name $name 0
    $secrets.Add($r.Value)
    $secrets.AddRange($r.Parts)
    return $r.Value
}

# Every value substituted into the characters from $start to $end of a resolution's Value, at any depth, added to
# $into: a value that lies wholly inside with all its parts, and of one that runs across an edge, the piece inside and
# the parts of its own that lie inside it.
function Add-PartsWithin($r, [int]$start, [int]$end, $into) {
    foreach ($s in $r.Subs) {
        $length = $s.R.Value.Length
        if ($s.Start -ge $end) { break }
        $from = [Math]::Max($start, $s.Start); $to = [Math]::Min($end, $s.Start + $length)
        if ($from -ge $to) { continue }
        if ($from -eq $s.Start -and $to -eq $s.Start + $length) { [void]$into.Add($s.R.Value); $into.UnionWith($s.R.Parts); continue }
        [void]$into.Add($r.Value.Substring($from, $to - $from))
        Add-PartsWithin $s.R ($from - $s.Start) ($to - $s.Start) $into
    }
}

# A URL split on its text, as the Postman source splits it, so that whatever a template put in its scheme, host or
# port cannot change where its password is: scheme://, then the authority up to the first / ? or #, in which a
# user:password@ ends at the last @ and the user at its first :. Returns the URL without that userinfo, the user and
# the password ($null for one it does not have), and where each starts in the URL.
function Split-BaseUrl([string]$url) {
    $m = [regex]::Match($url, '^([^/?#]*://)?([^/?#]*)(.*)$', [Text.RegularExpressions.RegexOptions]::Singleline)
    $scheme = $m.Groups[1].Value; $authority = $m.Groups[2].Value
    $out = @{ Url = $url; User = $null; Password = $null; UserAt = -1; PasswordAt = -1 }
    # A char, not a string: a string is searched in the user's culture, and one such as Thai ignores punctuation.
    $at = $authority.LastIndexOf([char]'@')
    if ($at -lt 0) { return $out }
    $info = $authority.Substring(0, $at)
    $out.Url = $scheme + $authority.Substring($at + 1) + $m.Groups[3].Value
    $out.UserAt = $scheme.Length
    $colon = $info.IndexOf([char]':')
    if ($colon -lt 0) { $out.User = $info; return $out }
    $out.User = $info.Substring(0, $colon); $out.Password = $info.Substring($colon + 1); $out.PasswordAt = $scheme.Length + $colon + 1
    return $out
}

# One layer of variables laid over those beneath it, as Insomnia lays them. A value that names its own variable in any
# form, as baseUrl = {{ baseUrl }}/v2 or {{ _.baseUrl }}/v2 does, extends the one beneath. The layer's other values are
# laid first, then each extension is resolved in the file's order, against them and what lies beneath, so the result
# is the same on every run; an extension that names another one of the layer reads it as it was beneath when that one
# comes later in the file.
function Add-Layer($layer) {
    if ($layer -isnot [Collections.IDictionary]) { return }
    $extending = [Collections.Generic.List[string]]::new()
    foreach ($k in @($layer.Keys)) {
        $v = $layer[$k]
        $extends = $v -is [string] -and $vars.ContainsKey($k) -and
            @([regex]::Matches($v, $templateRx) | Where-Object { (Get-TemplateName $_) -ceq $k }).Count -gt 0
        if ($extends) { $extending.Add($k) } else { $vars[$k] = $v; $extended.Remove($k) }
    }
    $resolved.Clear()
    foreach ($k in $extending) {
        $r = Resolve-Template $layer[$k] $k 0
        $extended[$k] = $r; $vars[$k] = $r.Value
        $resolved.Clear()
    }
}

# A name in Unicode's composed form (NFC), so that a name stored decomposed, as macOS can write an accent (an e and a
# combining acute), is the same text as one typed composed (U+00E9), as -eq read the two. .NET will not compose a name
# that holds a lone surrogate or U+FFFE, which stays as it is. As the Postman source's composed.
function Get-Composed([string]$name) {
    if ([regex]::IsMatch($name, '[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]|\uFFFE')) { return $name }
    try { return $name.Normalize() } catch { return $name }
}

# A name is matched exactly: ordinal, once both are composed (see Get-Composed), so that letter case and every other
# character count. -eq and -ceq compare strings as the invariant culture does, which reads a zero-width space or a soft
# hyphen as nothing; -eq also ignores letter case and reads a no-break space as a space. Either could choose a name the
# user did not give, and a name that differs from the one meant only in letter case may be another environment, such
# as production. As the Postman source's same_name.
function Test-SameName($name, [string]$wanted) {
    return [string]::Equals((Get-Composed ([string]$name)), (Get-Composed $wanted), [StringComparison]::Ordinal)
}

# A name composed (see Get-Composed) and folded to compare in any letter case: ordinal, and the same in every culture.
function Get-Folded([string]$name) { return (Get-Composed $name).ToUpperInvariant().ToLowerInvariant() }

# Whether a code point shows as its escape in a name (see Format-Name): a control or format character, the bidi marks
# among them, a line or paragraph separator, a space other than U+0020, a lone surrogate, an unassigned code point, the
# other default-ignorable ones, which draw nothing, and the blank Braille pattern and the object replacement character,
# which draw as a space. render.py draws the same as escapes in a body, save a tab and a variation selector after a
# symbol. Get-Skeleton's pattern lists the same code points in the Basic Multilingual Plane.
function Test-Unseen([int]$cp) {
    if ($cp -ge 0x20 -and $cp -le 0x7E) { return $false }
    $category = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($cp)
    if ($category -in 'Control', 'Format', 'LineSeparator', 'ParagraphSeparator', 'SpaceSeparator', 'Surrogate', 'OtherNotAssigned') { return $true }
    foreach ($r in (0x034F, 0x034F), (0x115F, 0x1160), (0x17B4, 0x17B5), (0x180B, 0x180F), (0x2800, 0x2800), (0x3164, 0x3164),
        (0xFE00, 0xFE0F), (0xFFA0, 0xFFA0), (0xFFFC, 0xFFFC), (0xE0100, 0xE01EF)) {
        if ($cp -ge $r[0] -and $cp -le $r[1]) { return $true }
    }
    return $false
}

# A name as the near-miss search reads it (see Get-NameHint): each space other than U+0020 read as one, every other
# character Test-Unseen names dropped, then composed and folded (see Get-Folded). Names with the same skeleton differ
# only in letter case or in characters a message shows as escapes. A loop that calls Test-Unseen on every character is
# slow in PowerShell, so in the Basic Multilingual Plane a pattern finds them: the categories Test-Unseen names save the
# space separators, its list of code points, and a lone surrogate. Past the plane, where it names only a format
# character, an unassigned code point and a variation selector from U+E0100 to U+E01EF, each run of surrogate pairs is
# looked at in one call. As the Postman source's skeleton.
function Get-Skeleton([string]$name) {
    $kept = [regex]::Replace([regex]::Replace($name, '\p{Zs}', ' '),
        '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Cn}\u034F\u115F\u1160\u17B4\u17B5\u180B-\u180F\u2800\u3164\uFE00-\uFE0F\uFFA0\uFFFC]|[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]', '')
    $kept = [regex]::Replace($kept, '(?:[\uD800-\uDBFF][\uDC00-\uDFFF])+', {
            param($m)
            $format = [Globalization.UnicodeCategory]::Format; $unassigned = [Globalization.UnicodeCategory]::OtherNotAssigned
            $run = [Text.StringBuilder]::new()
            for ($i = 0; $i -lt $m.Value.Length; $i += 2) {
                $cp = [char]::ConvertToUtf32($m.Value, $i)
                $category = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($cp)
                if ($category -ne $format -and $category -ne $unassigned -and ($cp -lt 0xE0100 -or $cp -gt 0xE01EF)) { [void]$run.Append($m.Value, $i, 2) }
            }
            return $run.ToString()
        })
    return Get-Folded $kept
}

# A name as a message shows it: in single quotes, a ' or a \ in it escaped with a \, and each character Test-Unseen
# names as its \u escape and four hex digits, or \U and eight past the Basic Multilingual Plane. A name that would show
# more than 80 characters is cut before the first that does not fit, and ... follows its closing quote. Names come
# from a shared data folder, so none can break the message's line, fake its quoting or make it long. As the Postman
# source's shown_name.
function Format-Name([string]$name) {
    $shown = [Text.StringBuilder]::new()
    $width = 0
    for ($i = 0; $i -lt $name.Length; $i++) {
        if ([char]::IsSurrogatePair($name, $i)) { $cp = [char]::ConvertToUtf32($name[$i], $name[$i + 1]); $text = $name.Substring($i, 2); $i++ }
        else { $cp = [int]$name[$i]; $text = [string]$name[$i] }
        if ($cp -eq 0x27 -or $cp -eq 0x5C) { $piece = '\' + $text; $used = 2 }
        elseif (Test-Unseen $cp) { $piece = if ($cp -le 0xFFFF) { '\u{0:x4}' -f $cp } else { '\U{0:x8}' -f $cp }; $used = $piece.Length }
        else { $piece = $text; $used = 1 }
        if ($width + $used -gt 80) { return "'" + $shown.ToString() + "'..." }
        [void]$shown.Append($piece)
        $width += $used
    }
    return "'" + $shown.ToString() + "'"
}

# Names as a message lists them, each as Format-Name shows it: 'A', 'A' and 'B', or 'A', 'B' and 'C'; past three, the
# first three and how many more.
function Join-Names($names) {
    $names = @($names)
    $shown = @($names | Select-Object -First 3 | ForEach-Object { Format-Name $_ })
    if ($names.Count -gt 3) { return ($shown -join ', ') + " and $($names.Count - 3) more" }
    if ($shown.Count -eq 1) { return $shown[0] }
    return ($shown[0..($shown.Count - 2)] -join ', ') + ' and ' + $shown[-1]
}

# How many edits apart names of lengths a and b may be and still count as close: one for every five characters of the
# longer, one at least and three at most; none when the longer is under three characters.
function Get-CloseEdits([int]$a, [int]$b) {
    $longer = [Math]::Max($a, $b)
    if ($longer -lt 3) { return 0 }
    return [Math]::Min(3, [Math]::Max(1, [int][Math]::Floor($longer / 5)))
}

# How many single-character edits turn a into b (an insertion, a deletion, a substitution, or a swap of two
# neighbours), or $most + 1 when that is more than $most. Only the cells within $most of the diagonal are worked out,
# and the work stops once two rows running are past $most, since no way to the end can skip both. As the Postman
# source's edits, with a character outside the Basic Multilingual Plane counted as its two UTF-16 halves.
function Get-Edits([string]$a, [string]$b, [int]$most) {
    $n = $a.Length; $m = $b.Length; $past = $most + 1
    if ([Math]::Abs($n - $m) -gt $most) { return $past }
    $x = [int[]]$a.ToCharArray(); $y = [int[]]$b.ToCharArray()
    $before = $null
    $row = [int[]]::new($m + 1)
    for ($j = 0; $j -le $m; $j++) { $row[$j] = [Math]::Min($j, $past) }
    for ($i = 1; $i -le $n; $i++) {
        $new = [int[]]::new($m + 1)
        [Array]::Fill($new, $past)
        $new[0] = [Math]::Min($i, $past)
        $last = [Math]::Min($m, $i + $most)
        for ($j = [Math]::Max(1, $i - $most); $j -le $last; $j++) {
            $d = $row[$j - 1]
            if ($x[$i - 1] -ne $y[$j - 1]) { $d++ }
            if ($row[$j] + 1 -lt $d) { $d = $row[$j] + 1 }
            if ($new[$j - 1] + 1 -lt $d) { $d = $new[$j - 1] + 1 }
            if ($i -gt 1 -and $j -gt 1 -and $x[$i - 1] -eq $y[$j - 2] -and $x[$i - 2] -eq $y[$j - 1] -and $before[$j - 2] + 1 -lt $d) { $d = $before[$j - 2] + 1 }
            $new[$j] = [Math]::Min($d, $past)
        }
        if ([Linq.Enumerable]::Min($new) -gt $most -and [Linq.Enumerable]::Min($row) -gt $most) { return $past }
        $before = $row; $row = $new
    }
    return $row[$m]
}

# What the message for a name that matched none adds about those that came near it, or nothing. In turn: the names that
# differ from it only in letter case, compared folded (see Get-Folded); else those that differ only in letter case or
# in characters a message shows as escapes, compared as skeletons (see Get-Skeleton); else the closest, the fewest
# edits apart within a few (see Get-CloseEdits), compared as skeletons too. It lists three at most and counts the rest
# (see Join-Names). Each is shown, never chosen: a name in another letter case may be another environment, such as
# production. Names only, never a value. Among more than 1000 names, or for a name past 128 characters, only letter
# case is looked at, and otherwise only names of 128 characters at most are, so a shared data folder cannot make the
# search slow. As the Postman source's name_hint.
function Get-NameHint([string]$wanted, $names) {
    # Each name is composed once, here, and compared and folded inline as Test-SameName and Get-Folded do it: a shared
    # data folder may hold many names, and a loop that calls functions on each is slow in PowerShell.
    $want = Get-Composed $wanted
    $folded = $want.ToUpperInvariant().ToLowerInvariant()
    $composed = [Collections.Generic.SortedDictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($n in $names) { $n = [string]$n; if (-not $composed.ContainsKey($n)) { $composed[$n] = Get-Composed $n } }
    $unique = [Collections.Generic.List[string]]::new()
    $cased = [Collections.Generic.List[string]]::new()
    foreach ($pair in $composed.GetEnumerator()) {
        if ([string]::Equals($pair.Value, $want, [StringComparison]::Ordinal)) { continue }  # the name wanted itself
        $unique.Add($pair.Key)
        if ([string]::Equals($pair.Value.ToUpperInvariant().ToLowerInvariant(), $folded, [StringComparison]::Ordinal)) { $cased.Add($pair.Key) }
    }
    if ($cased.Count) { return "; names are case-sensitive, and $(Join-Names $cased) $(Get-Differ $cased) only in letter case" }
    if ($unique.Count -gt 1000 -or $wanted.Length -gt 128) { return '' }
    $near = @(foreach ($n in $unique) { if ($n.Length -le 128) { $n } })
    $shape = Get-Skeleton $wanted
    $shapes = @(foreach ($n in $near) { Get-Skeleton $n })
    $sameShape = @(for ($i = 0; $i -lt $near.Count; $i++) { if ([string]::Equals($shapes[$i], $shape, [StringComparison]::Ordinal)) { $near[$i] } })
    if ($sameShape.Count) {
        return "; names are matched exactly, and $(Join-Names $sameShape) $(Get-Differ $sameShape) only in letter case or in characters shown as escapes"
    }
    $closest = [Collections.Generic.List[string]]::new()
    $least = 4  # more edits than Get-CloseEdits ever allows
    for ($i = 0; $i -lt $near.Count; $i++) {
        # One further off than the closest yet is of no use, so the search stops sooner.
        $most = [Math]::Min((Get-CloseEdits $shape.Length $shapes[$i].Length), $least)
        if ($most -eq 0) { continue }
        $d = Get-Edits $shape $shapes[$i] $most
        if ($d -gt $most) { continue }
        if ($d -lt $least) { $least = $d; $closest.Clear() }
        $closest.Add($near[$i])
    }
    if (-not $closest.Count) { return '' }
    return "; the closest $(if ($closest.Count -eq 1) { 'name is' } else { 'names are' }) $(Join-Names $closest)"
}

# The verb for names that differ from the one wanted: one differs, more differ.
function Get-Differ($names) { return $(if (@($names).Count -eq 1) { 'differs' } else { 'differ' }) }

# The message for a lookup that did not find exactly one: what was looked for, how many were found, and when none was,
# the names that came near it (see Get-NameHint).
function Get-LookupError([string]$what, [int]$found, [string]$wanted, $names) {
    $text = "expected one $what, found $found"
    if ($found -eq 0) { $text += Get-NameHint $wanted $names }
    return $text
}

# The collection and the top-level folder whose auth, environment and headers apply.
$workspaces = Read-InsomniaDb 'insomnia.Workspace.db'
$environments = Read-InsomniaDb 'insomnia.Environment.db'
$collections = @($workspaces.Values | Where-Object { $_['scope'] -eq 'collection' })
$collectionDoc = @($collections | Where-Object { Test-SameName $_['name'] $Collection })
if ($collectionDoc.Count -ne 1) {
    throw (Get-LookupError "Insomnia collection named $(Format-Name $Collection)" $collectionDoc.Count $Collection @($collections | ForEach-Object { $_['name'] }))
}
$collectionId = $collectionDoc[0]['_id']
$topFolders = @((Read-InsomniaDb 'insomnia.RequestGroup.db').Values | Where-Object { $_['parentId'] -eq $collectionId })

# Auth is set when it has a type, is not disabled, and is not 'none': Insomnia's No Auth. Inherit is {}.
function Test-Auth($doc) {
    $a = $doc['authentication']
    return [bool]($a -is [Collections.IDictionary] -and $a['type'] -and $a['type'] -ne 'none' -and -not $a['disabled'])
}
$folderDoc = $null
if ($Folder) {
    $match = @($topFolders | Where-Object { Test-SameName $_['name'] $Folder })
    if ($match.Count -ne 1) {
        throw (Get-LookupError "top-level folder $(Format-Name $Folder) in $(Format-Name $Collection)" $match.Count $Folder @($topFolders | ForEach-Object { $_['name'] }))
    }
    $folderDoc = $match[0]
} else {
    $withAuth = @($topFolders | Where-Object { Test-Auth $_ })
    if ($withAuth.Count -gt 1) { throw "'$Collection' has $($withAuth.Count) top-level folders with auth; pass -Folder" }
    if ($withAuth.Count -eq 1) { $folderDoc = $withAuth[0] }
}
$folderName = if ($folderDoc) { [string]$folderDoc['name'] } else { $null }

# The message for a credential that resolves to an empty value: it names the folder and the environment, labels both,
# and never the value or a variable inside it.
function Get-EmptyCredentialError([string]$what) {
    return "the $what on folder '$folderName' resolves to an empty value: is a variable it uses empty in '$Environment', or kept in a sub-environment not chosen?"
}

# Variables, as Insomnia layers them: the global environment's base, the chosen sub-environment, then the folder's own
# environment (see Add-Layer).
$envName, $subName = $Environment.Split('/', 2)
$globals = @($workspaces.Values | Where-Object { $_['scope'] -eq 'environment' })
$global = @($globals | Where-Object { Test-SameName $_['name'] $envName })
if ($global.Count -ne 1) {
    throw (Get-LookupError "Insomnia global environment named $(Format-Name $envName)" $global.Count $envName @($globals | ForEach-Object { $_['name'] }))
}
$baseEnv = @($environments.Values | Where-Object { $_['parentId'] -eq $global[0]['_id'] })
if ($baseEnv.Count -ne 1) { throw "expected one base environment under '$envName', found $($baseEnv.Count)" }
$layers = @(, $baseEnv[0]['data'])
if ($subName) {
    $subs = @($environments.Values | Where-Object { $_['parentId'] -eq $baseEnv[0]['_id'] })
    $sub = @($subs | Where-Object { Test-SameName $_['name'] $subName })
    if ($sub.Count -ne 1) {
        throw (Get-LookupError "sub-environment $(Format-Name $subName) under $(Format-Name $envName)" $sub.Count $subName @($subs | ForEach-Object { $_['name'] }))
    }
    $layers += , $sub[0]['data']
}
if ($folderDoc) { $layers += , $folderDoc['environment'] }
foreach ($layer in $layers) { Add-Layer $layer }

# The base URL is configuration, and the record shows it as resolved: scheme, host, port and path. Only its userinfo
# holds a credential, typed or templated: the password, or the user when there is no password (see $userIsKey), with
# every value substituted into it. Variable names are case-sensitive, but the default name, baseUrl, also finds the
# one variable spelt baseURL or BaseUrl, if there is only one.
if (-not $vars.ContainsKey($BaseUrlVar)) {
    $like = [string[]]@($vars.Keys | Where-Object { $_ -ieq $BaseUrlVar })
    [Array]::Sort($like, [StringComparer]::Ordinal)
    if ($BaseUrlVar -ceq 'baseUrl' -and $like.Count -eq 1) { $BaseUrlVar = $like[0] }
    elseif ($like.Count -gt 0) {
        $names = @($like | ForEach-Object { "'$_'" }) -join ' and '
        throw "environment '$Environment' has no '$BaseUrlVar' variable; variable names are case-sensitive, and it has $names`: name one with --base-url-var"
    } else { throw "environment '$Environment' has no '$BaseUrlVar' variable" }
}
$b = Get-Variable $BaseUrlVar '' 0
$baseUrl = $b.Value.TrimEnd('/')
if (-not $baseUrl.StartsWith('https://', [StringComparison]::Ordinal)) { throw "'$BaseUrlVar' must be an https:// URL" }
if (-not $Path.StartsWith('/', [StringComparison]::Ordinal)) { $Path = '/' + $Path }
# An @ after the scheme means the base URL may hold credentials that did not parse: an unencoded / ? or # in a user or
# a password ends the authority early (see Split-BaseUrl), so no secret is found there, and .NET takes part of the
# credential for the host or the port. An error naming that host (a DNS failure, say) would print it, lowercased. So
# when the URL cannot be built or the request fails, the error is this one, which quotes nothing.
$credentialsInUrl = $baseUrl.IndexOf([char]'@', 'https://'.Length) -ge 0
$credentialsError = 'the request failed: the base URL holds credentials that could not be parsed or reached; percent-encode any / ? # or @ in its user or password'
$split = Split-BaseUrl $baseUrl
# A user with no password, or an empty one (https://TOKEN@host, or TOKEN:@host), is the credential itself, as the
# Postman source holds: a service such as GitHub takes a token for the user. Beside a password, the user is shown.
$userIsKey = [bool]$split.User -and -not $split.Password
$within = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
if ($split.Password) {
    [void]$within.Add($split.Password)
    Add-PartsWithin $b $split.PasswordAt ($split.PasswordAt + $split.Password.Length) $within
} elseif ($userIsKey) {
    [void]$within.Add($split.User)
    Add-PartsWithin $b $split.UserAt ($split.UserAt + $split.User.Length) $within
}
foreach ($s in $within) { $secrets.Add($s); $secrets.Add([Uri]::UnescapeDataString($s)) }

# Auth and headers from the folder. $shownHeaders holds each header as the record shows it: its name and a value that
# is not a secret as resolved, a secret as ********. An API key or a bearer token that resolves to an empty value was
# never supplied, so the call stops here, before anything is sent, as in the Postman source.
$headers = [ordered]@{ 'Accept' = 'application/json'; 'User-Agent' = 'api-call' }
$shownHeaders = [ordered]@{ 'Accept' = 'application/json'; 'User-Agent' = 'api-call' }
$authText = 'none'
$queryKey = $null; $queryValue = $null
$cookieKey = $null; $cookieValue = $null
if ($folderDoc -and (Test-Auth $folderDoc)) {
    $a = $folderDoc['authentication']
    switch ($a['type']) {
        'apikey' {
            # A name or a value that Insomnia stores encrypted comes from the caller: -AuthName, and the variable
            # -AuthVar names. One it stores as plain text is used as stored.
            $storedKey = [string]$a['key']; $storedValue = [string]$a['value']
            $missing = @()
            if ((Test-Encrypted $storedKey) -and -not $AuthName) { $missing += "--auth-name (the key's name)" }
            if ((Test-Encrypted $storedValue) -and -not $AuthVar) { $missing += '--auth-var (the variable that holds its value)' }
            if ($missing.Count -gt 0) {
                throw "Insomnia stores the API key on folder '$folderName' encrypted, so it cannot be read here: pass $($missing -join ' and ')"
            }
            $k = if (Test-Encrypted $storedKey) { $AuthName } else { (Resolve-Template $storedKey).Value }
            $v = if (Test-Encrypted $storedValue) { Resolve-SecretVariable $AuthVar '--auth-var' } else { Resolve-Secret $storedValue }
            if (-not $v) { throw (Get-EmptyCredentialError 'API key') }
            switch ([string]$a['addTo']) {
                'queryParams' { $queryKey = $k; $queryValue = $v; $authText = "API key in query parameter $k" }
                'cookie' { $cookieKey = $k; $cookieValue = $v; $authText = "API key in cookie $k" }
                { $_ -in '', 'header' } { $headers[$k] = $v; $shownHeaders[$k] = '********'; $authText = "API key in header $k" }
                default { throw "API key on folder '$folderName' is added to '$($a['addTo'])', which is not supported (header, query parameter or cookie)" }
            }
        }
        'bearer' {
            $storedToken = [string]$a['token']
            if ((Test-Encrypted $storedToken) -and -not $AuthVar) {
                throw "Insomnia stores the bearer token on folder '$folderName' encrypted, so it cannot be read here: pass --auth-var (the variable that holds the token)"
            }
            $t = if (Test-Encrypted $storedToken) { Resolve-SecretVariable $AuthVar '--auth-var' } else { Resolve-Secret $storedToken }
            if (-not $t) { throw (Get-EmptyCredentialError 'bearer token') }
            $p = if ($a['prefix']) { (Resolve-Template ([string]$a['prefix'])).Value } else { 'Bearer' }
            $headers['Authorization'] = "$p $t"; $shownHeaders['Authorization'] = "$p ********"; $authText = 'bearer token'
        }
        default { throw "auth type '$($a['type'])' on folder '$folderName' is not supported (API key and bearer only)" }
    }
}
# The standard headers that never carry a credential. A value the folder templates for one of them is configuration,
# shown as resolved as a typed value is, so that Accept: {{ accept }} cannot make every JSON response's Content-Type a
# secret. A content header such as Content-Type, which a GET does not send, is no secret either. Every other templated
# header value is a secret. Names compare in any letter case.
$plainHeaders = [Collections.Generic.HashSet[string]]::new([string[]]@('Accept', 'Accept-Charset', 'Accept-Encoding',
        'Accept-Language', 'Cache-Control', 'Connection', 'Content-Language', 'Content-Length', 'Content-Type', 'Host',
        'Origin', 'Pragma', 'Referer', 'User-Agent', 'X-Forwarded-For', 'X-Forwarded-Host', 'X-Forwarded-Proto',
        'X-Requested-With'), [StringComparer]::OrdinalIgnoreCase)
foreach ($h in @($folderDoc ? $folderDoc['headers'] : @())) {
    if ($h -isnot [Collections.IDictionary] -or $h['disabled'] -or -not $h['name']) { continue }
    $name = (Resolve-Template ([string]$h['name'])).Value
    $raw = [string]$h['value']
    if ($raw -match '\{\{' -and -not $plainHeaders.Contains($name)) { $headers[$name] = Resolve-Secret $raw; $shownHeaders[$name] = '********' }
    else { $value = (Resolve-Template $raw).Value; $headers[$name] = $value; $shownHeaders[$name] = $value }
}
# An API key added to a cookie goes first in the Cookie header, ahead of any the folder sets. A cookie is one
# name=value pair: a ; or , in the value, or a ; , or = in the name, would send the key as two cookies or more, part
# of it as a name of its own.
if ($null -ne $cookieKey) {
    if ($cookieKey -match '[;,=]' -or $cookieValue -match '[;,]') {
        throw "the API key on folder '$folderName' cannot be sent as one cookie: its name or value holds a ; or a , (or its name an =)"
    }
    $pair = "$cookieKey=$cookieValue"; $shownPair = "$cookieKey=********"
    if ($headers.Contains('Cookie')) { $pair += '; ' + $headers['Cookie']; $shownPair += '; ' + $shownHeaders['Cookie'] }
    $headers['Cookie'] = $pair; $shownHeaders['Cookie'] = $shownPair
}

# The URL goes without its userinfo, which .NET would not send. The url the record shows is the one sent, normalized
# as .NET sends it, with the userinfo put back as the base URL had it and its password masked, and its user too when
# that is the credential: both are found on the text (see Split-BaseUrl), never by parsing it. A base URL holding an @
# that .NET cannot build fails with $credentialsError, whose words quote none of it.
try {
    $builder = [UriBuilder]::new($split.Url + $Path)
    $shownUrl = $builder.Uri.AbsoluteUri
    if ($null -ne $split.User) {
        $start = $builder.Uri.Scheme + '://'
        $shownUser = if ($userIsKey) { '********' } else { $split.User }
        $shownUrl = $start + $shownUser + $(if ($null -ne $split.Password) { ':********' }) + '@' + $shownUrl.Substring($start.Length)
    }
    if ($queryKey) {
        $pair = [Uri]::EscapeDataString($queryKey) + '=' + [Uri]::EscapeDataString($queryValue)
        $existing = $builder.Query.TrimStart('?')
        $builder.Query = if ($existing) { "$existing&$pair" } else { $pair }
        $shownUrl = $shownUrl + ($(if ($existing) { '&' } else { '?' })) + [Uri]::EscapeDataString($queryKey) + '=********'
    }
    $uri = $builder.Uri
} catch {
    if ($credentialsInUrl) { throw $credentialsError }
    throw
}
# As Insomnia (libcurl) and Postman do: the URL's user and password, percent-decoded, go as basic auth, unless the
# auth already set Authorization. The user is shown beside a password; the password, a user with none, and the basic
# token are secrets.
if (($split.User -or $null -ne $split.Password) -and -not @($headers.Keys | Where-Object { $_ -ieq 'Authorization' })) {
    $plain = [Uri]::UnescapeDataString($split.User) + ':' + $(if ($null -ne $split.Password) { [Uri]::UnescapeDataString($split.Password) } else { '' })
    $basic = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($plain))
    $secrets.Add($basic)
    $headers['Authorization'] = "Basic $basic"; $shownHeaders['Authorization'] = 'Basic ********'
    $via = if ($userIsKey) { 'basic auth from the base URL as ********' }
    elseif ($split.User) { "basic auth from the base URL as $($split.User)" }
    else { 'basic auth from the base URL, with an empty user' }
    $authText = if ($authText -eq 'none') { $via } else { "$authText, and $via" }
}

# The client certificate the collection holds for this host. As in Insomnia, a host may carry a * wildcard, and a
# port, which is compared as a number with 443 assumed when either side has none.
function Test-HostMatch([string]$pattern, [Uri]$u) {
    $p = ($pattern.Trim() -replace '^[A-Za-z][A-Za-z0-9+.\-]*://', '') -replace '[/?#].*$', ''
    $hostPart = $p; $portPart = ''
    if ($p -match '^(.*):([^:\]]*)$') { $hostPart = $Matches[1]; $portPart = $Matches[2] }
    $hostRx = '^' + ([regex]::Escape($hostPart) -replace '\\\*', '.*') + '$'
    if ($u.Host -notmatch $hostRx) { return $false }
    if ($portPart.Contains('*')) {
        $portRx = '^' + ([regex]::Escape($portPart) -replace '\\\*', '.*') + '$'
        return ($(if ($u.IsDefaultPort) { '' } else { [string]$u.Port })) -match $portRx
    }
    $want = 0
    if (-not [int]::TryParse($portPart, [ref]$want) -or $want -le 0) { $want = 443 }
    return $u.Port -eq $want
}
# A .pfx or .p12 file opened with the passphrase a text file holds, for a certificate whose file and passphrase
# Insomnia stores encrypted. The passphrase may stand alone in the text file or among other words, as in a note. The
# file is tried with no passphrase, then with the whole text, each line, what follows a : or an = on a line, and each
# word, each also without the quotes or punctuation around it. The first that opens it is used, and registered as a
# secret. None is printed. The text file holds 1024 characters at most, so that few are tried.
function Open-CertificateFile([string]$file, [string]$passFile) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "there is no certificate file at '$file'" }
    if ($file -notmatch '\.(pfx|p12)$') { throw '--cert-file takes a .pfx or .p12 file' }
    $fileName = [IO.Path]::GetFileName($file)
    $candidates = [Collections.Generic.List[string]]::new()
    $candidates.Add('')
    if ($passFile) {
        if (-not (Test-Path -LiteralPath $passFile -PathType Leaf)) { throw "there is no passphrase file at '$passFile'" }
        $passName = [IO.Path]::GetFileName($passFile)
        $text = [IO.File]::ReadAllText($passFile)
        if ($text.Length -gt 1024) { throw "the passphrase file '$passName' holds more than 1024 characters" }
        $forms = [Collections.Generic.List[string]]::new()
        $forms.Add($text)
        foreach ($line in ($text -split "`r?`n")) {
            $forms.Add($line)
            foreach ($separator in [char]':', [char]'=') {
                $first = $line.IndexOf($separator)
                if ($first -ge 0) { $forms.Add($line.Substring($first + 1)); $forms.Add($line.Substring($line.LastIndexOf($separator) + 1)) }
            }
            $forms.AddRange([string[]]($line -split '\s+'))
        }
        foreach ($form in $forms) {
            foreach ($candidate in @($form.Trim(), $form.Trim().Trim('"', "'", '.', ',', ';', '(', ')', '[', ']'))) {
                if ($candidate -and -not $candidates.Contains($candidate)) { $candidates.Add($candidate) }
            }
        }
    }
    foreach ($candidate in $candidates) {
        $opened = $null
        try { $opened = [Security.Cryptography.X509Certificates.X509Certificate2]::new($file, $candidate) } catch { $opened = $null }
        if ($opened) {
            if ($candidate) { $secrets.Add($candidate) }
            return $opened
        }
    }
    if (-not $passFile) { throw "the certificate file '$fileName' needs a passphrase: pass --cert-pass-file (a text file that holds it)" }
    throw "nothing in '$passName' opens '$fileName'"
}

$certDocs = @((Read-InsomniaDb 'insomnia.ClientCertificate.db').Values | Where-Object {
        $_['parentId'] -eq $collectionId -and -not $_['disabled'] -and $_['host'] -and (Test-HostMatch ([string]$_['host']) $uri) })
if ($certDocs.Count -gt 1) {
    # The host is named only when it cannot be part of a credential that did not parse (see $credentialsInUrl).
    throw "'$Collection' has $($certDocs.Count) client certificates for $(if ($credentialsInUrl) { "the base URL's host" } else { $uri.Host })"
}
$cert = $null; $certName = $null
if ($certDocs.Count -eq 1) {
    $c = $certDocs[0]
    if (@('pfx', 'cert', 'key', 'passphrase' | Where-Object { Test-Encrypted ([string]$c[$_]) }).Count -gt 0) {
        # Insomnia holds a certificate for this host, with its file or its passphrase stored encrypted. The caller's
        # stands in for it: -CertFile, opened with the passphrase -CertPassFile holds. The host is named only when
        # it cannot be part of a credential that did not parse (see $credentialsInUrl).
        if (-not $CertFile) {
            $hostShown = if ($credentialsInUrl) { "the base URL's host" } else { $uri.Host }
            throw "Insomnia stores the client certificate for $hostShown encrypted, so it cannot be read here: pass --cert-file (the certificate, a .pfx or .p12 file) and, if it has a passphrase, --cert-pass-file (a text file that holds it)"
        }
        $cert = Open-CertificateFile $CertFile $CertPassFile
        $certName = [IO.Path]::GetFileName($CertFile)
    } else {
        $pass = [string]$c['passphrase']
        if ($pass) { $secrets.Add($pass) }
        $pfx = if ($c['pfx']) { [string]$c['pfx'] } elseif ([string]$c['cert'] -match '\.(pfx|p12)$') { [string]$c['cert'] } else { $null }
        if ($pfx) {
            $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new($pfx, $pass)
            $certName = [IO.Path]::GetFileName($pfx)
        } elseif ($c['cert'] -and $c['key']) {
            $cert = if ($pass) { [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromEncryptedPemFile([string]$c['cert'], $pass, [string]$c['key']) }
            else { [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPemFile([string]$c['cert'], [string]$c['key']) }
            $certName = [IO.Path]::GetFileName([string]$c['cert'])
        }
    }
}

# The headers go on the message only if they are well formed. A line break or other control character in a name or a
# value would let a shared collection write headers of its own, or a second request, so it is refused. A content
# header such as Content-Type has nowhere to go on a GET, which carries no content: .NET does not send it, so neither
# does the record list it.
$message = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get, $uri)
foreach ($k in @($headers.Keys)) {
    $v = [string]$headers[$k]
    if ($k -match '[\x00-\x1f\x7f]') { throw "a header name on folder '$folderName' holds a line break or another control character; refusing to send it" }
    if ($v -match '[\x00-\x08\x0a-\x1f\x7f]') { throw "header '$k' on folder '$folderName' holds a line break or another control character in its value; refusing to send it" }
    if ($message.Headers.TryAddWithoutValidation($k, $v)) { continue }
    if ([Net.Http.ByteArrayContent]::new([byte[]]@()).Headers.TryAddWithoutValidation($k, $v)) { $shownHeaders.Remove($k); continue }
    throw "header '$k' on folder '$folderName' is not a valid HTTP header name"
}
$requestHeaders = $shownHeaders
# The url, the path and the auth's description come from configuration and the path typed, never from a response, so a
# secret in them (a tenant id sent in a templated header and named in the base URL, say) is masked, not refused. Every
# secret is registered by now.
$shownUrl = Hide-SecretForms $shownUrl $secrets
$shownPath = Hide-SecretForms $Path $secrets
$authText = Hide-SecretForms $authText $secrets

# The body as text: a byte order mark wins, as in .NET's own reading, then the declared charset if .NET knows it,
# then UTF-8. An unknown charset, such as the common misspelling utf8, is no reason to lose a response.
function ConvertFrom-Body([byte[]]$bytes, [string]$charset) {
    foreach ($e in @([Text.UTF8Encoding]::new($true), [Text.UTF32Encoding]::new($false, $true), [Text.UnicodeEncoding]::new($false, $true),
            [Text.UnicodeEncoding]::new($true, $true), [Text.UTF32Encoding]::new($true, $true))) {
        $bom = $e.GetPreamble()
        if ($bytes.Length -ge $bom.Length -and [Linq.Enumerable]::SequenceEqual([byte[]]$bytes[0..($bom.Length - 1)], $bom)) {
            return $e.GetString($bytes, $bom.Length, $bytes.Length - $bom.Length)
        }
    }
    $encoding = $null
    if ($charset) { try { $encoding = [Text.Encoding]::GetEncoding($charset.Trim().Trim('"', "'")) } catch { $encoding = $null } }
    if (-not $encoding) { $encoding = [Text.UTF8Encoding]::new($false) }
    return $encoding.GetString($bytes)
}

# The request goes through HttpClient, as Invoke-WebRequest's does, with redirects off: a redirect is recorded as the
# response, never followed, since .NET would resend a key header to whatever host it points at.
$handler = [Net.Http.HttpClientHandler]::new()
$handler.AllowAutoRedirect = $false
if ($cert) { [void]$handler.ClientCertificates.Add($cert) }
$client = [Net.Http.HttpClient]::new($handler)
$client.Timeout = [TimeSpan]::FromSeconds($TimeoutSec)
$sent = [DateTimeOffset]::Now
$watch = [Diagnostics.Stopwatch]::StartNew()
try {
    $response = $client.SendAsync($message).GetAwaiter().GetResult()
    $bytes = $response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
} catch {
    # A base URL holding an @ may have put part of a credential in the host the message names (see $credentialsInUrl).
    if ($credentialsInUrl) { throw $credentialsError }
    # The .NET exception under PowerShell's wrapper, with its cause; the trap masks any secret the message quotes.
    $e = $_.Exception
    while ($e -is [Management.Automation.MethodInvocationException] -and $e.InnerException) { $e = $e.InnerException }
    $text = [string]$e.Message
    if ($e.InnerException -and $e.InnerException.Message -and -not $text.Contains($e.InnerException.Message)) { $text += ' ' + $e.InnerException.Message }
    throw "the request failed: $text"
} finally {
    $watch.Stop()
    $client.Dispose()
    if ($cert) { $cert.Dispose() }
}
$body = ConvertFrom-Body $bytes ($response.Content.Headers.ContentType ? $response.Content.Headers.ContentType.CharSet : $null)

# .NET keeps Content-* headers on the content and the rest on the response; gather both, then pick the four shown.
$all = @{}
foreach ($pair in $response.Headers) { $all[$pair.Key.ToLowerInvariant()] = ($pair.Value -join ', ') }
foreach ($pair in $response.Content.Headers) { $all[$pair.Key.ToLowerInvariant()] = ($pair.Value -join ', ') }
$responseHeaders = [ordered]@{}
foreach ($h in 'Content-Type', 'Content-Length', 'Date', 'Location') { if ($all.ContainsKey($h.ToLowerInvariant())) { $responseHeaders[$h] = $all[$h.ToLowerInvariant()] } }

# Times in ISO 8601 whatever the user's culture, whose time separator or calendar could otherwise change them.
$invariant = [Globalization.CultureInfo]::InvariantCulture
$json = [ordered]@{
    source          = 'insomnia'
    environment     = $Environment
    collection      = $Collection
    folder          = $folderName
    method          = 'GET'
    path            = $shownPath
    url             = $shownUrl
    auth            = $authText
    request_headers = $requestHeaders
    client_cert     = $certName
    status          = [int]$response.StatusCode
    elapsed_ms      = [int]$watch.ElapsedMilliseconds
    sent            = $sent.ToString("yyyy'-'MM'-'dd'T'HH':'mm':'ss'.'fffzzz", $invariant)
    sent_utc        = $sent.UtcDateTime.ToString("yyyy'-'MM'-'dd'T'HH':'mm':'ss'.'fff'Z'", $invariant)
    response_headers = $responseHeaders
    body            = $body
} | ConvertTo-Json -Depth 6 -Compress -EscapeHandling EscapeNonAscii

# No secret may appear in what is printed or drawn from it: in any string of the record a request or a response put
# there, and in those strings as the JSON writes them, read every way Get-Readings knows. render.py draws the body as
# returned; the decoded readings go further, for any reader that decodes it. The environment, collection and folder
# names are the record's own labels, chosen by the user, and the field names and times hold nothing from a variable,
# so none of them is a reason to refuse.
$shown = @($shownUrl, $shownPath, $authText, $certName, $body) + @($requestHeaders.Keys) + @($requestHeaders.Values) + @($responseHeaders.Values)
$shown += ConvertTo-Json -InputObject $shown -Compress -EscapeHandling EscapeNonAscii
if (Test-Exposed $shown $secrets) { throw 'refusing to print: a secret would appear in the output' }
Write-Out $false $json
