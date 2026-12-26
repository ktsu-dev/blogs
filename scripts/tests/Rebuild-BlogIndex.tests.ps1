#!/usr/bin/env pwsh

<#
.SYNOPSIS
    Checks Rebuild-BlogIndex.ps1 against the failures it actually had.

.DESCRIPTION
    Every case here is a defect observed by running the script, not a hypothetical.
    Run with pwsh: ./scripts/tests/Rebuild-BlogIndex.tests.ps1

    Fixtures are generated into a temp directory so the cases do not depend on which posts
    happen to be in content/blog on the day they run.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Script = Join-Path (Join-Path $PSScriptRoot '..') 'Rebuild-BlogIndex.ps1' | Resolve-Path
$script:Pwsh = (Get-Process -Id $PID).Path
$script:Failures = 0
$script:Count = 0

# Builds a blog repository layout: $root/content/blog/<name>.md for each post supplied.
function New-Fixture {
    param([hashtable[]]$Posts)

    $root = Join-Path ([System.IO.Path]::GetTempPath()) "blog-index-$([guid]::NewGuid())"
    $blog = Join-Path (Join-Path $root 'content') 'blog'
    New-Item -ItemType Directory -Path $blog -Force | Out-Null

    foreach ($post in $Posts) {
        $frontmatter = @(
            '---'
            "title: `"$($post.title)`""
            'author: "Test Author"'
            "created: $($post.created)"
            "status: $($post.status)"
            "description: `"$(if ($post.description) { $post.description } else { "Description of $($post.title)" })`""
            "categories: [`"$($post.category)`"]"
            "tags: [`"$($post.tag)`"]"
            "slug: `"$($post.slug)`""
            '---'
            ''
            'Body text.'
        ) -join "`n"

        # Written as UTF-8 with no BOM, as the posts in content/blog are, whatever the edition's default.
        [System.IO.File]::WriteAllText((Join-Path $blog "$($post.slug).md"), $frontmatter, [System.Text.UTF8Encoding]::new($false))
    }

    return $root
}

function New-Post {
    param([string]$Slug, [string]$Title, [string]$Created, [string]$Status = 'published',
        [string]$Category = 'Development', [string]$Tag = 'csharp', [string]$Description = '')

    return @{ slug = $Slug; title = $Title; created = $Created; status = $Status; category = $Category; tag = $Tag; description = $Description }
}

# The script is run as a child process rather than dot-sourced, for two reasons: it is how every
# real caller invokes it (the workflow, rebuild-blog.bat, and the command in CLAUDE.md), and the
# Set-StrictMode above would otherwise leak into it and fail on conveniences it legitimately uses.
# It also gives each run its own process, which the determinism case below depends on.
function Invoke-Index {
    param([string]$Root)

    & $script:Pwsh -NoProfile -File $script:Script -Path $Root *>$null
    if ($LASTEXITCODE -ne 0) {
        throw "the script exited with $LASTEXITCODE"
    }
    return Get-Content -LiteralPath (Join-Path $Root 'README.md') -Raw
}

function Assert-Case {
    param([string]$Name, [scriptblock]$Body)

    $script:Count++
    try {
        $problem = & $Body
        if ($problem) {
            $script:Failures++
            Write-Host "FAIL  $Name" -ForegroundColor Red
            Write-Host "      $problem" -ForegroundColor Red
            return
        }
        Write-Host "ok    $Name" -ForegroundColor Green
    }
    catch {
        $script:Failures++
        Write-Host "FAIL  $Name" -ForegroundColor Red
        Write-Host "      threw: $($_.Exception.Message)" -ForegroundColor Red
    }
}

# The reason this file exists. The "Posts by Tags" sections were emitted in the key order of a
# plain hashtable, which varies between processes, so two runs over identical content produced
# different README.md files. refresh-blog-index.yml commits README.md whenever it differs, so
# this turned into an "Auto-update blog index" commit on every push, forever.
#
# Two runs in ONE process cannot catch it: string hashing is randomized per process, not per
# call. The runs have to be in separate pwsh processes.
Assert-Case -Name 'two runs over the same content produce the same index' -Body {
    $root = New-Fixture -Posts @(
        (New-Post -Slug 'alpha' -Title 'Alpha' -Created '2025-01-01' -Tag 'csharp')
        (New-Post -Slug 'bravo' -Title 'Bravo' -Created '2025-02-01' -Tag 'debugging')
        (New-Post -Slug 'charlie' -Title 'Charlie' -Created '2025-03-01' -Tag 'architecture')
        (New-Post -Slug 'delta' -Title 'Delta' -Created '2025-04-01' -Tag 'performance')
        (New-Post -Slug 'echo' -Title 'Echo' -Created '2025-05-01' -Tag 'security')
        (New-Post -Slug 'foxtrot' -Title 'Foxtrot' -Created '2025-06-01' -Tag 'automation')
        (New-Post -Slug 'golf' -Title 'Golf' -Created '2025-07-01' -Tag 'observability')
        (New-Post -Slug 'hotel' -Title 'Hotel' -Created '2025-08-01' -Tag 'case-study')
        (New-Post -Slug 'india' -Title 'India' -Created '2025-09-01' -Tag 'unreal-engine')
        (New-Post -Slug 'juliet' -Title 'Juliet' -Created '2025-10-01' -Tag 'git-worktrees')
        (New-Post -Slug 'kilo' -Title 'Kilo' -Created '2025-11-01' -Tag 'msbuild')
    )
    try {
        $renders = @(1..4 | ForEach-Object { Invoke-Index -Root $root })

        $distinct = @($renders | Select-Object -Unique)
        if ($distinct.Count -ne 1) {
            $orders = $renders | ForEach-Object {
                (@($_ -split "`n" | Select-String -Pattern '^### ' -Raw) -join ' | ')
            }
            return "$($distinct.Count) distinct results across 4 runs. Section orders:`n      $($orders -join "`n      ")"
        }
        return $null
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

# The tag sections are an editorial order, not an alphabetical one, so the table's order is the
# expected output order. Pinning it is what keeps the [ordered] on $tagGroups from being
# "simplified" back to a plain hashtable later.
Assert-Case -Name 'tag sections follow the order declared in $tagGroups' -Body {
    # One tag per group, each chosen because it belongs to exactly one group, so all 11 sections
    # are emitted. Covering every group is what gives the case its teeth: with a handful of
    # sections an unordered hashtable lands on the right order often enough to pass by luck.
    $tagForGroup = [ordered]@{
        '.NET and C#'                 = 'csharp'
        'Build Systems and MSBuild'   = 'build-server'
        'Troubleshooting and Debugging' = 'debugging'
        'Architecture and Design'     = 'architecture'
        'Development Tools'           = 'git-worktrees'
        'Performance and Optimization' = 'performance'
        'Game Development'            = 'unreal-engine'
        'DevOps and Automation'       = 'automation'
        'Security'                    = 'security'
        'Observability'               = 'observability'
        'Team Practices'              = 'case-study'
    }

    $n = 0
    $posts = foreach ($group in $tagForGroup.Keys) {
        $n++
        $id = '{0:D2}' -f $n
        New-Post -Slug "post-$id" -Title "Post $id" -Created "2025-01-$id" -Tag $tagForGroup[$group]
    }

    $root = New-Fixture -Posts $posts
    try {
        $readme = Invoke-Index -Root $root
        $tagsSection = ($readme -split '## Posts by Tags')[1]
        $sections = @($tagsSection -split "`n" | Select-String -Pattern '^### ' -Raw)

        $expected = @($tagForGroup.Keys | ForEach-Object { "### $_" })
        if (($sections -join '|') -ne ($expected -join '|')) {
            return "expected [$($expected -join ', ')]`n      got      [$($sections -join ', ')]"
        }
        return $null
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

# Sort-Object is not stable. With few enough tied items it happens to preserve input order, so a
# two-post fixture proves nothing — this uses enough tied posts to get past that threshold and
# actually scramble. Two posts already share a created date in content/blog today.
Assert-Case -Name 'posts sharing a created date are ordered by title' -Body {
    $posts = 1..40 | ForEach-Object {
        $n = '{0:D2}' -f $_
        New-Post -Slug "post-$n" -Title "Post $n" -Created '2025-07-18'
    }
    $root = New-Fixture -Posts $posts
    try {
        $readme = Invoke-Index -Root $root
        $titles = @($readme -split "`n" |
            Select-String -Pattern '^### \[(Post \d\d)\]' |
            ForEach-Object { $_.Matches[0].Groups[1].Value })

        $expected = @(1..40 | ForEach-Object { 'Post {0:D2}' -f $_ })
        if (($titles -join ',') -ne ($expected -join ',')) {
            return "tied posts came out as [$($titles -join ', ')]"
        }
        return $null
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

# The acceptance criterion from ktsu-dev/blogs#2: the documented command has to find the posts on
# whatever platform it runs on. The path is built from a separator-free child segment so that it
# resolves the same way under pwsh on Linux/macOS and Windows PowerShell 5.1 via rebuild-blog.bat.
Assert-Case -Name 'every published post is found and indexed' -Body {
    $root = New-Fixture -Posts @(
        (New-Post -Slug 'alpha' -Title 'Alpha' -Created '2025-01-01')
        (New-Post -Slug 'bravo' -Title 'Bravo' -Created '2025-02-01')
        (New-Post -Slug 'charlie' -Title 'Charlie' -Created '2025-03-01')
    )
    try {
        $readme = Invoke-Index -Root $root
        foreach ($title in @('Alpha', 'Bravo', 'Charlie')) {
            if ($readme -notmatch "\[$title\]\(\./content/blog/") {
                return "$title is missing from the index"
            }
        }
        if ($readme -notmatch '\*\*Total Posts:\*\* 3') {
            return 'the index did not report 3 posts'
        }
        return $null
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

# Only status: published reaches the index. Guards the filter against a refactor of the sort.
Assert-Case -Name 'drafts and reviews stay out of the index' -Body {
    $root = New-Fixture -Posts @(
        (New-Post -Slug 'shipped' -Title 'Shipped' -Created '2025-01-01' -Status 'published')
        (New-Post -Slug 'wip' -Title 'Wip' -Created '2025-02-01' -Status 'draft')
        (New-Post -Slug 'pending' -Title 'Pending' -Created '2025-03-01' -Status 'review')
    )
    try {
        $readme = Invoke-Index -Root $root
        if ($readme -match '\[Wip\]' -or $readme -match '\[Pending\]') {
            return 'an unpublished post reached the index'
        }
        if ($readme -notmatch '\[Shipped\]') {
            return 'the published post is missing'
        }
        return $null
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

# ktsu-dev/blogs#6: month names, and the order of categories and titles, came from the current
# culture, and Set-Content -Encoding UTF8 writes a byte order mark under Windows PowerShell 5.1 only.
# A German machine wrote "Juli 18, 2025", which the workflow then committed back to English. de-DE
# catches the month names. lt-LT catches the sort: it orders y between i and k, so a culture-
# sensitive sort puts "Yarn" before "Java".
Assert-Case -Name 'the index is the same bytes, with no BOM, whatever the current culture' -Body {
    $root = New-Fixture -Posts @(
        (New-Post -Slug 'alpha' -Title 'Yak' -Created '2025-07-18' -Category 'Yarn')
        (New-Post -Slug 'bravo' -Title 'Jay' -Created '2025-07-18' -Category 'Java')
        (New-Post -Slug 'charlie' -Title 'Kite' -Created '2025-02-08' -Category 'Kotlin')
    )
    try {
        $readmePath = Join-Path $root 'README.md'
        $renders = foreach ($culture in @('', 'de-DE', 'lt-LT')) {
            $command = "[System.Globalization.CultureInfo]::CurrentCulture = [System.Globalization.CultureInfo]::new('$culture'); & '$($script:Script)' -Path '$root'"
            & $script:Pwsh -NoProfile -Command $command *>$null
            if ($LASTEXITCODE -ne 0) {
                return "the run under culture '$culture' exited with $LASTEXITCODE"
            }
            $bytes = [System.IO.File]::ReadAllBytes($readmePath)
            if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
                return "the run under culture '$culture' wrote a byte order mark"
            }
            [pscustomobject]@{ Culture = $culture; Text = [System.Text.Encoding]::UTF8.GetString($bytes) }
        }

        $invariant = $renders[0].Text
        foreach ($expected in @('**Published:** July 18, 2025', '**Published:** February 8, 2025')) {
            if (-not $invariant.Contains($expected)) {
                return "the invariant run is missing [$expected]"
            }
        }
        $categoryOrder = @($invariant -split "`n" | Where-Object { $_ -match '^### (Java|Kotlin|Yarn)$' })
        if (($categoryOrder -join ',') -ne '### Java,### Kotlin,### Yarn') {
            return "categories came out as [$($categoryOrder -join ', ')]"
        }
        foreach ($render in $renders | Select-Object -Skip 1) {
            if ($render.Text -cne $invariant) {
                $changed = @(Compare-Object ($invariant -split "`n") ($render.Text -split "`n") |
                    ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" })
                return "the $($render.Culture) run differs from the invariant run:`n      $($changed -join "`n      ")"
            }
        }
        return $null
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

# ktsu-dev/blogs#5: the frontmatter template in CLAUDE.md carries an inline comment on status:, and
# the parser kept it as part of the value, so a post copied from the template was skipped as not
# published. The first post is that template verbatim. The second puts comments on title: and
# created: too, beside # characters that are part of the value and must survive.
Assert-Case -Name 'inline # comments in frontmatter are not part of the value' -Body {
    $root = New-Fixture -Posts @()
    $blog = Join-Path (Join-Path $root 'content') 'blog'
    $template = @(
        '---'
        'title: "Post Title"'
        'author: "Matt Edmondson"'
        'created: 2025-07-18'
        'modified: 2025-07-18'
        'status: published          # draft | review | published'
        'description: "One-line summary used in the index"'
        'categories: ["Development", "C#"]'
        'tags: ["csharp", "topic-tag"]'
        'keywords: ["SEO keyword phrases"]'
        'slug: "url-friendly-post-name"'
        '---'
        ''
        'Body text.'
    ) -join "`n"
    $commented = @(
        '---'
        'title: "Why # Matters"   # the # inside the quotes is part of the title'
        'author: "Test Author"'
        'created: 2025-06-01      # first draft'
        'status: published # ready'
        "description: Matt's notes on C# # not part of the description"
        'categories: ["Development", "C#"] # flow sequence'
        'tags: ["csharp"]'
        'slug: "commented"'
        '---'
        ''
        'Body text.'
    ) -join "`n"
    Set-Content -LiteralPath (Join-Path $blog 'url-friendly-post-name.md') -Value $template
    Set-Content -LiteralPath (Join-Path $blog 'commented.md') -Value $commented
    try {
        $readme = Invoke-Index -Root $root
        $expected = @(
            '### [Post Title](./content/blog/url-friendly-post-name.md)'
            '**Published:** July 18, 2025'
            '### [Why # Matters](./content/blog/commented.md)'
            '**Published:** June 1, 2025'
            "Matt's notes on C#`n"
            '**Categories:** Development, C#'
        )
        foreach ($line in $expected) {
            if (-not $readme.Contains($line)) {
                return "the index is missing [$line]"
            }
        }
        if ($readme -notmatch '\*\*Total Posts:\*\* 2') {
            return 'the index did not report 2 posts'
        }
        if ($readme.Contains('draft | review') -or $readme.Contains('first draft') -or $readme.Contains('not part of')) {
            return 'a comment reached the index'
        }
        $statuses = @($readme -split "`n" | Where-Object { $_.StartsWith('**Status:**') })
        if (@($statuses | Where-Object { $_ -ne '**Status:** published' }).Count -gt 0) {
            return "unexpected status lines: [$($statuses -join ', ')]"
        }
        return $null
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

# ktsu-dev/blogs#4: rebuild-blog.bat runs the script without -Path, and a double-click starts it
# with the current directory set to scripts\. The default used to be the current directory, so it
# looked for scripts/content/blog, found nothing and exited 1. Every other case passes -Path, so
# this one copies the script into a fixture's scripts/ folder and runs it from three places.
Assert-Case -Name 'without -Path the repository the script lives in is indexed, from any directory' -Body {
    $root = New-Fixture -Posts @(
        (New-Post -Slug 'alpha' -Title 'Alpha' -Created '2025-01-01')
    )
    $elsewhere = Join-Path ([System.IO.Path]::GetTempPath()) "blog-index-elsewhere-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $elsewhere -Force | Out-Null
    try {
        $scripts = Join-Path $root 'scripts'
        New-Item -ItemType Directory -Path $scripts -Force | Out-Null
        $copy = Join-Path $scripts 'Rebuild-BlogIndex.ps1'
        Copy-Item -LiteralPath $script:Script -Destination $copy
        $readmePath = Join-Path $root 'README.md'

        foreach ($cwd in @($scripts, $root, $elsewhere)) {
            if (Test-Path -LiteralPath $readmePath) {
                Remove-Item -LiteralPath $readmePath
            }
            Push-Location -LiteralPath $cwd
            try {
                & $script:Pwsh -NoProfile -File $copy *>$null
            }
            finally {
                Pop-Location
            }
            if ($LASTEXITCODE -ne 0) {
                return "run from $cwd exited with $LASTEXITCODE"
            }
            if (-not (Test-Path -LiteralPath $readmePath)) {
                return "run from $cwd did not write the repository's README.md"
            }
            if ((Get-Content -LiteralPath $readmePath -Raw) -notmatch '\[Alpha\]\(\./content/blog/') {
                return "run from $cwd did not index the repository's posts"
            }
        }
        return $null
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force
        Remove-Item -LiteralPath $elsewhere -Recurse -Force
    }
}

# ktsu-dev/blogs#12: quotes were stripped before the sequence check, so a quoted title in brackets
# was read as a sequence and lost its brackets and commas. Sequence items were split on every comma,
# so the category "Dev, Ops" became two categories, and quote escapes were never decoded.
Assert-Case -Name 'quoted values keep their brackets, commas and escaped quotes' -Body {
    $root = New-Fixture -Posts @()
    $blog = Join-Path (Join-Path $root 'content') 'blog'
    $bracketed = @(
        '---'
        'title: "[Video] Async, Await and You [Part 1]"'
        'author: "Test Author"'
        'created: 2025-03-01'
        'status: published'
        'description: "He said \"hello\" and left a \\ behind"'
        'categories: ["Dev, Ops", ''C#'', Plain]'
        'tags: ["csharp"]'
        'slug: "bracketed"'
        '---'
        ''
        'Body text.'
    ) -join "`n"
    $escaped = @(
        '---'
        "title: 'Matt''s Guide to `"Things`"'"
        'author: "Test Author"'
        'created: 2025-02-01'
        'status: published'
        "description: '[Not] a sequence, either'"
        "categories: ['It''s, quoted']"
        'tags: ["csharp"]'
        'slug: "escaped"'
        '---'
        ''
        'Body text.'
    ) -join "`n"
    Set-Content -LiteralPath (Join-Path $blog 'bracketed.md') -Value $bracketed
    Set-Content -LiteralPath (Join-Path $blog 'escaped.md') -Value $escaped
    try {
        $readme = Invoke-Index -Root $root
        $expected = @(
            '### [[Video] Async, Await and You [Part 1]](./content/blog/bracketed.md)'
            'He said "hello" and left a \ behind'
            '**Categories:** Dev, Ops, C#, Plain'
            '### Dev, Ops'
            '### [Matt''s Guide to "Things"](./content/blog/escaped.md)'
            '[Not] a sequence, either'
            '### It''s, quoted'
        )
        foreach ($line in $expected) {
            if (-not $readme.Contains($line)) {
                return "the index is missing [$line]"
            }
        }
        $categories = @($readme -split "`n" | Where-Object { $_ -match '^### [^\[]' } |
            Where-Object { $_ -in @('### Dev', '### Ops', '### It''s', '### quoted') })
        if ($categories.Count -gt 0) {
            return "a quoted category was split: [$($categories -join ', ')]"
        }
        return $null
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

# ktsu-dev/blogs#13: a created value with Z or an offset was converted to the machine's local time,
# so the published date, and the newest-first order, depended on the time zone of whoever ran the
# script. Each run sets TZ for its own child process, which .NET reads on Linux and macOS. Windows
# takes the zone from the system instead, so there the runs agree whatever the fix and the case
# only checks the dates.
Assert-Case -Name 'dates with Z or an offset are used as written, whatever the time zone' -Body {
    $root = New-Fixture -Posts @(
        (New-Post -Slug 'utc' -Title 'Utc' -Created '2025-07-18T02:00:00Z')
        (New-Post -Slug 'ahead' -Title 'Ahead' -Created '2025-07-18T23:30:00+10:00')
        (New-Post -Slug 'behind' -Title 'Behind' -Created '2025-07-17T22:00:00-08:00')
    )
    $savedTz = $env:TZ
    try {
        $renders = foreach ($tz in @('UTC', 'America/Los_Angeles', 'Australia/Melbourne')) {
            $env:TZ = $tz
            [pscustomobject]@{ Zone = $tz; Text = Invoke-Index -Root $root }
        }

        $first = $renders[0].Text
        $expected = @(
            "### [Ahead](./content/blog/ahead.md)`n`n**Published:** July 18, 2025"
            "### [Utc](./content/blog/utc.md)`n`n**Published:** July 18, 2025"
            "### [Behind](./content/blog/behind.md)`n`n**Published:** July 17, 2025"
        )
        foreach ($text in $expected) {
            if (-not $first.Contains($text)) {
                return "the $($renders[0].Zone) run is missing [$($text -replace "`n", ' / ')]"
            }
        }
        $order = @($first -split "`n" |
            Select-String -Pattern '^### \[(Ahead|Utc|Behind)\]' |
            ForEach-Object { $_.Matches[0].Groups[1].Value } |
            Select-Object -First 3)
        if (($order -join ',') -ne 'Ahead,Utc,Behind') {
            return "newest first came out as [$($order -join ', ')]"
        }
        foreach ($render in $renders | Select-Object -Skip 1) {
            if ($render.Text -cne $first) {
                $changed = @(Compare-Object ($first -split "`n") ($render.Text -split "`n") |
                    ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" })
                return "the $($render.Zone) run differs from the $($renders[0].Zone) run:`n      $($changed -join "`n      ")"
            }
        }
        return $null
    }
    finally {
        $env:TZ = $savedTz
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

# ktsu-dev/blogs#11: the end of the frontmatter was the first --- anywhere after the opening one,
# so a --- inside a value cut the frontmatter short. The fields after it were lost, status among
# them, and the published post was skipped. The closing delimiter has to be a line of its own. The
# second post uses CRLF line endings with trailing white space on its delimiters, which still count.
Assert-Case -Name 'a --- inside a frontmatter value does not end the frontmatter' -Body {
    $root = New-Fixture -Posts @()
    $blog = Join-Path (Join-Path $root 'content') 'blog'
    $dashes = @(
        '---'
        'title: "Before --- after"'
        'author: "Test Author"'
        'created: 2025-03-04'
        'description: "Old --- new, compared"'
        'status: published'
        'categories: ["Dashes"]'
        'tags: ["csharp"]'
        'slug: "dashes"'
        '---'
        ''
        'Body text.'
        ''
        '---'
        ''
        'A thematic break in the body.'
    ) -join "`n"
    $crlf = @(
        '---  '
        'title: "Carriage Returns"'
        'author: "Test Author"'
        'created: 2025-02-01'
        'description: "Written on Windows"'
        'status: published'
        'categories: ["Windows"]'
        'tags: ["csharp"]'
        'slug: "crlf"'
        "--- `t"
        ''
        'Body text.'
    ) -join "`r`n"
    Set-Content -LiteralPath (Join-Path $blog 'dashes.md') -Value $dashes
    Set-Content -LiteralPath (Join-Path $blog 'crlf.md') -Value $crlf
    try {
        $readme = Invoke-Index -Root $root
        $expected = @(
            '### [Before --- after](./content/blog/dashes.md)'
            '**Published:** March 4, 2025'
            'Old --- new, compared'
            '**Categories:** Dashes'
            '### [Carriage Returns](./content/blog/crlf.md)'
            '**Categories:** Windows'
        )
        foreach ($line in $expected) {
            if (-not $readme.Contains($line)) {
                return "the index is missing [$line]"
            }
        }
        if ($readme -notmatch '\*\*Total Posts:\*\* 2') {
            return 'the index did not report 2 posts'
        }
        return $null
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

# ktsu-dev/blogs#7: rebuild-blog.bat runs Windows PowerShell 5.1, whose Get-Content reads a file with
# no BOM in the ANSI code page, so an em dash came out as "â€”" and was written into README.md that
# way. pwsh 7 reads UTF-8 by default, so the run below gives Get-Content a Latin-1 default, as 5.1's
# Windows-1252 would be, and the script has to name the encoding it reads posts in to get past it.
Assert-Case -Name 'non-ASCII frontmatter reaches the index unchanged when the default encoding is not UTF-8' -Body {
    $title = "Caf$([char]0x00E9) notes"
    $description = "Hooks $([char]0x2014) for large files"
    $root = New-Fixture -Posts @(
        (New-Post -Slug 'alpha' -Title $title -Created '2025-07-18' -Description $description)
    )
    try {
        $command = "`$PSDefaultParameterValues['Get-Content:Encoding'] = [System.Text.Encoding]::Latin1; & '$($script:Script)' -Path '$root'"
        & $script:Pwsh -NoProfile -Command $command *>$null
        if ($LASTEXITCODE -ne 0) {
            return "the script exited with $LASTEXITCODE"
        }
        $readme = [System.IO.File]::ReadAllText((Join-Path $root 'README.md'), [System.Text.Encoding]::UTF8)
        foreach ($expected in @($title, $description)) {
            if (-not $readme.Contains($expected)) {
                return "the index is missing [$expected]"
            }
        }
        return $null
    }
    finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}

Write-Host ''
if ($script:Failures -gt 0) {
    Write-Host "$script:Failures of $script:Count case(s) failed." -ForegroundColor Red
    exit 1
}

Write-Host "All $script:Count case(s) passed." -ForegroundColor Green
