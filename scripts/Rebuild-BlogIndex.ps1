#!/usr/bin/env pwsh

<#
.SYNOPSIS
    Rebuilds the blog index in README.md by scanning markdown files and parsing their frontmatter.

.DESCRIPTION
    This script scans the repository for markdown files (excluding README.md), parses their YAML frontmatter,
    and regenerates the README.md file with an organized index of all blog posts.

.PARAMETER Path
    The root path of the blog repository. Defaults to the parent directory of the script.

.EXAMPLE
    .\Rebuild-BlogIndex.ps1
    
.EXAMPLE
    .\Rebuild-BlogIndex.ps1 -Path "C:\path\to\blog"

.NOTES
    Author: Generated for Matt Edmondson's Blog
    This script requires PowerShell 5.1 or later.
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$Path
)

# The default is the repository root, found from the script's own location rather than the current
# directory. rebuild-blog.bat is meant to be double-clicked, which starts it with the current
# directory set to scripts\, so a current-directory default found no posts and exited 1.
if (-not $Path) {
    $Path = Split-Path -Parent $PSScriptRoot
}

# Removes a trailing YAML comment from a frontmatter value. A comment starts at a # that is outside
# quotes and either begins the value or follows white space, so C# and "Why # matters" keep their #.
# As in YAML, a quote only opens a quoted scalar at the start of the value or of a flow-sequence
# item, so the apostrophe in an unquoted "Matt's post # note" doesn't hide the comment after it.
# Without this, the CLAUDE.md template's `status: published          # draft | review | published`
# read as a status other than "published", and the post silently never reached the index.
function Remove-YamlComment {
    param([string]$Value)

    $quote = [char]0
    $previous = [char]0   # the last non-white-space character outside quotes; 0 at the start
    for ($i = 0; $i -lt $Value.Length; $i++) {
        $c = $Value[$i]
        if ($quote -ne [char]0) {
            if ($c -eq $quote) {
                $quote = [char]0
                $previous = $c
            }
            continue
        }
        if ($c -eq '#' -and ($i -eq 0 -or [char]::IsWhiteSpace($Value[$i - 1]))) {
            return $Value.Substring(0, $i).TrimEnd()
        }
        if (($c -eq '"' -or $c -eq "'") -and ($previous -eq [char]0 -or $previous -eq '[' -or $previous -eq ',')) {
            $quote = $c
        }
        elseif (-not [char]::IsWhiteSpace($c)) {
            $previous = $c
        }
    }
    return $Value
}

# Reads one YAML scalar: a "double-quoted" value has its \" and \\ escapes decoded, a 'single-quoted'
# one has '' read as ', and an unquoted one is returned as it is. Other escapes, such as \n, are left
# as written rather than guessed at; nothing in a title or description needs them.
function ConvertFrom-YamlScalar {
    param([string]$Text)

    $Text = $Text.Trim()
    if ($Text.Length -ge 2 -and $Text[0] -eq '"' -and $Text[$Text.Length - 1] -eq '"') {
        $inner = $Text.Substring(1, $Text.Length - 2)
        return [regex]::Replace($inner, '\\(["\\])', { param($m) $m.Groups[1].Value })
    }
    if ($Text.Length -ge 2 -and $Text[0] -eq "'" -and $Text[$Text.Length - 1] -eq "'") {
        return $Text.Substring(1, $Text.Length - 2).Replace("''", "'")
    }
    return $Text
}

# Splits the inside of a flow sequence, [a, "b, c", 'd'], at the commas that are outside quotes,
# so "Dev, Ops" stays one item. The items keep their quotes for ConvertFrom-YamlScalar. As in
# Remove-YamlComment, a quote only opens a quoted item at the start of the item.
function Split-YamlFlowSequence {
    param([string]$Content)

    $items = New-Object 'System.Collections.Generic.List[string]'
    $current = New-Object System.Text.StringBuilder
    $quote = [char]0
    for ($i = 0; $i -lt $Content.Length; $i++) {
        $c = $Content[$i]
        if ($quote -ne [char]0) {
            [void]$current.Append($c)
            if ($quote -eq '"' -and $c -eq '\' -and $i + 1 -lt $Content.Length) {
                $i++
                [void]$current.Append($Content[$i])
            }
            elseif ($c -eq $quote) {
                if ($quote -eq "'" -and $i + 1 -lt $Content.Length -and $Content[$i + 1] -eq "'") {
                    $i++
                    [void]$current.Append($Content[$i])
                }
                else {
                    $quote = [char]0
                }
            }
            continue
        }
        if ($c -eq ',') {
            $items.Add($current.ToString())
            [void]$current.Clear()
            continue
        }
        if (($c -eq '"' -or $c -eq "'") -and $current.ToString().Trim().Length -eq 0) {
            $quote = $c
        }
        [void]$current.Append($c)
    }
    $items.Add($current.ToString())

    return @($items | Where-Object { $_.Trim().Length -gt 0 })
}

# Function to parse YAML frontmatter from markdown files
function Get-BlogPostMetadata {
    param(
        [Parameter(Mandatory)]
        [string]$FilePath
    )
    
    try {
        # Posts are UTF-8 without a BOM. Windows PowerShell 5.1, which rebuild-blog.bat runs, reads a
        # BOM-less file in the ANSI code page unless told otherwise, so an em dash in a title came out
        # as "â€”" and was written into README.md that way (ktsu-dev/blogs#7). -Encoding UTF8 reads
        # UTF-8 on 5.1 and 7+ alike, and still accepts a file that has a BOM.
        $content = Get-Content -LiteralPath $FilePath -Raw -Encoding UTF8
        
        # The frontmatter opens and closes with a line that is exactly --- (trailing white space and
        # the \r of a CRLF line allowed). Searching for the first --- after the opening one found a
        # --- inside a value, such as title: "Before --- after", and cut the frontmatter there, so
        # the fields after it, status among them, were lost and a published post was skipped.
        $lines = $content -split "`n"
        if ($lines.Count -eq 0 -or $lines[0] -notmatch '^---\s*$') {
            Write-Warning "File $FilePath does not contain YAML frontmatter"
            return $null
        }

        $frontmatterEnd = -1
        for ($i = 1; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^---\s*$') {
                $frontmatterEnd = $i
                break
            }
        }
        if ($frontmatterEnd -eq -1) {
            Write-Warning "File $FilePath has malformed YAML frontmatter"
            return $null
        }

        # 1..0 would count down and take the opening line, so an empty frontmatter is its own case.
        $yamlContent = ''
        if ($frontmatterEnd -gt 1) {
            $yamlContent = ($lines[1..($frontmatterEnd - 1)] -join "`n").Trim()
        }
        
        # Parse YAML manually (simple key-value parser)
        $metadata = @{}
        $yamlContent -split "`n" | ForEach-Object {
            $line = $_.Trim()
            if ($line -and -not $line.StartsWith('#')) {
                if ($line -match '^([^:]+):\s*(.*)$') {
                    $key = $matches[1].Trim()
                    $value = Remove-YamlComment -Value $matches[2].Trim()
                    
                    # Only an unquoted value in brackets is a sequence. Quotes used to be stripped
                    # first, so title: "[Video] Async [Part 1]" was taken for a sequence and lost
                    # its brackets and commas.
                    if ($value -match '^\[(.*)\]$') {
                        $value = @(Split-YamlFlowSequence -Content $matches[1] | ForEach-Object { ConvertFrom-YamlScalar -Text $_ })
                    }
                    else {
                        $value = ConvertFrom-YamlScalar -Text $value
                    }
                    
                    $metadata[$key] = $value
                }
            }
        }
        
        # Add file information
        $fileInfo = Get-Item -Path $FilePath
        $metadata['FileName'] = $fileInfo.Name
        $metadata['FilePath'] = $fileInfo.Name
        $metadata['RelativePath'] = "./content/blog/$($fileInfo.Name)"
        
        return $metadata
    }
    catch {
        Write-Error "Error processing file $FilePath : $($_.Exception.Message)"
        return $null
    }
}

# Everything that reaches README.md is culture-invariant, because the index has to be the same bytes
# whoever runs the script: the workflow on windows-latest, rebuild-blog.bat under Windows PowerShell
# 5.1, or pwsh on a de-DE machine. Left to the current culture, a German run wrote "Juli 18, 2025",
# and the workflow then committed the README back to English.
$script:Invariant = [System.Globalization.CultureInfo]::InvariantCulture

# A date is used as written. DateTime.Parse converted a value carrying Z or an offset to the
# machine's local time, so 2025-07-18T02:00:00Z published as July 17 in Los Angeles and July 18 in
# UTC, and the README differed with the time zone of whoever ran the script. A DateTimeOffset keeps
# the clock time the post states, and .DateTime is that clock time with the offset dropped. A bare
# yyyy-MM-dd has no offset to drop and reads the same as before.
function ConvertTo-BlogDate {
    param([string]$DateString)

    return [DateTimeOffset]::Parse($DateString, $script:Invariant).DateTime
}

# A total order on text: invariant and case-insensitive first, which is how the index has always
# been ordered, then ordinal so that values differing only in case still come out the same way on
# every run. Sort-Object can't give this: it sorts with the current culture, and -Culture "" (the
# invariant culture's name) falls back to the current culture too.
function Compare-InvariantText {
    param([string]$Left, [string]$Right)

    $result = [StringComparer]::InvariantCultureIgnoreCase.Compare($Left, $Right)
    if ($result -eq 0) {
        $result = [string]::CompareOrdinal($Left, $Right)
    }
    return $result
}

# Sorts by the text $Key gives for each item, in Compare-InvariantText order. -Unique keeps the first
# of each run of keys that are equal ignoring case, as Sort-Object -Unique did.
function Sort-InvariantText {
    param([object[]]$Items, [scriptblock]$Key = { param($item) $item }, [switch]$Unique)

    $list = New-Object 'System.Collections.Generic.List[object]'
    foreach ($item in $Items) {
        $list.Add($item)
    }
    $list.Sort([System.Comparison[object]] {
            param($x, $y)
            Compare-InvariantText -Left ([string](& $Key $x)) -Right ([string](& $Key $y))
        })

    $sorted = @()
    $lastKey = $null
    foreach ($item in $list) {
        $itemKey = [string](& $Key $item)
        if ($Unique -and $null -ne $lastKey -and [StringComparer]::InvariantCultureIgnoreCase.Equals($itemKey, $lastKey)) {
            continue
        }
        $sorted += , $item
        $lastKey = $itemKey
    }
    return , $sorted
}

# Function to format date for display
function Format-BlogDate {
    param([string]$DateString)
    
    if ([string]::IsNullOrEmpty($DateString)) {
        return "Unknown"
    }
    
    try {
        $date = ConvertTo-BlogDate -DateString $DateString
        return $date.ToString("MMMM d, yyyy", $script:Invariant)
    }
    catch {
        return $DateString
    }
}

# Main script
Write-Host "Rebuilding blog index..." -ForegroundColor Cyan

# Find all markdown files in the content/blog directory except README.md
# Join-Path is nested rather than given a "content\blog" child segment: a separator embedded in a
# single argument is not portable, and the three-argument form that would replace it needs
# PowerShell 6+, which rebuild-blog.bat (Windows PowerShell 5.1) does not have.
$blogPosts = Get-ChildItem -Path (Join-Path (Join-Path $Path "content") "blog") -Filter "*.md" -File |
    Where-Object { $_.Name -ne "README.md" }

Write-Host "Found $($blogPosts.Count) blog post(s)" -ForegroundColor Green

# Parse metadata from each post
$posts = @()
foreach ($post in $blogPosts) {
    Write-Host "   Processing: $($post.Name)" -ForegroundColor Gray
    $metadata = Get-BlogPostMetadata -FilePath $post.FullName
    if ($metadata -and $metadata.status -eq "published") {
        $posts += $metadata
    }
    elseif ($metadata) {
        Write-Host "   Skipping: $($post.Name) (status: $($metadata.status))" -ForegroundColor Yellow
    }
}

if ($posts.Count -eq 0) {
    Write-Error "No valid blog posts found with status 'published'"
    exit 1
}

Write-Host "Found $($posts.Count) published blog post(s)" -ForegroundColor Green

# Sort posts by date (newest first), breaking ties on title.
# Sort-Object is not a stable sort, so posts sharing a created date are not guaranteed to keep
# their input order. The tiebreaker is what makes the result reproducible: the workflow commits
# README.md whenever it differs, so an unordered tie becomes a spurious commit on every push.
# Titles aren't compared by Sort-Object, which would use the current culture. They are put in
# invariant order first, and that position is then the tiebreaker for the sort by date.
$byTitle = Sort-InvariantText -Items $posts -Key { param($post) $post.title }
$dated = for ($i = 0; $i -lt $byTitle.Count; $i++) {
    $created = try { ConvertTo-BlogDate -DateString $byTitle[$i].created } catch { [DateTime]::MinValue }
    [pscustomobject]@{ Post = $byTitle[$i]; Created = $created; Index = $i }
}
$sortedPosts = @($dated | Sort-Object -Property @{ Expression = { $_.Created }; Descending = $true }, Index |
    ForEach-Object { $_.Post })

# Generate README content
$readmeContent = @()
$readmeContent += "# ktsu.dev Blog"
$readmeContent += ""
$readmeContent += "Welcome to the ktsu.dev technical blog. This is where I share my experiences, insights, and deep dives into software development, debugging adventures, and architectural discoveries."
$readmeContent += ""

# Latest Posts section
$readmeContent += "## Latest Posts"
$readmeContent += ""

foreach ($post in $sortedPosts) {
    $readmeContent += "### [$($post.title)]($($post.RelativePath))"
    $readmeContent += ""
    $publishedDate = Format-BlogDate -DateString $post.created
    $status = if ($post.status) { $post.status } else { "Unknown" }
    $readmeContent += "**Published:** $publishedDate"
    $readmeContent += ""
    $readmeContent += "**Status:** $status"
    $readmeContent += ""
    
    if ($post.categories) {
        $categories = if ($post.categories -is [array]) { $post.categories -join ', ' } else { $post.categories }
        $readmeContent += "**Categories:** $categories"
        $readmeContent += ""
    }
    
    if ($post.tags) {
        $tags = if ($post.tags -is [array]) { $post.tags -join ', ' } else { $post.tags }
        $readmeContent += "**Tags:** $tags"
        $readmeContent += ""
    }
    
    if ($post.description) {
        $readmeContent += $post.description
        $readmeContent += ""
    }
    $readmeContent += "---"
    $readmeContent += ""
}

# Generate category sections
$categories = @{}
foreach ($post in $posts) {
    if ($post.categories) {
        $postCategories = if ($post.categories -is [array]) { $post.categories } else { @($post.categories) }
        foreach ($category in $postCategories) {
            if (-not $categories[$category]) {
                $categories[$category] = @()
            }
            $categories[$category] += $post
        }
    }
}

$readmeContent += "## Posts by Category"
$readmeContent += ""

foreach ($category in (Sort-InvariantText -Items @($categories.Keys))) {
    $readmeContent += "### $category"
    foreach ($post in $categories[$category]) {
        $readmeContent += "- [$($post.title)]($($post.RelativePath))"
    }
    $readmeContent += ""
}

# Generate tag sections
$tags = @{}
foreach ($post in $posts) {
    if ($post.tags) {
        $postTags = if ($post.tags -is [array]) { $post.tags } else { @($post.tags) }
        foreach ($tag in $postTags) {
            if (-not $tags[$tag]) {
                $tags[$tag] = @()
            }
            $tags[$tag] += $post
        }
    }
}

# Group tags by category for better organization.
# [ordered] is load-bearing, not decoration: the "Posts by Tags" sections are emitted in key order,
# and a plain hashtable enumerates its keys in an order that varies between processes. That made
# every run produce a different README.md, and the workflow commits README.md whenever it differs.
$tagGroups = [ordered]@{
    '.NET and C#' = @('dotnet', 'csharp', 'nuget', 'msbuild', 'visual-studio')
    'Build Systems and MSBuild' = @('msbuild', 'build-server', 'nuget', 'visual-studio')
    'Troubleshooting and Debugging' = @('debugging', 'troubleshooting')
    'Architecture and Design' = @('architecture', 'design-flaw', 'design-patterns', 'type-safety', 'strong-typing')
    'Development Tools' = @('git-worktrees', 'visual-studio')
    'Performance and Optimization' = @('performance', 'memory-management', 'concurrency', 'threading')
    'Game Development' = @('unreal-engine', 'game-development')
    'DevOps and Automation' = @('devops', 'automation', 'git')
    'Security' = @('security')
    'Observability' = @('observability', 'distributed-systems')
    'Team Practices' = @('team-management', 'case-study', 'conference-notes')
}

$readmeContent += "## Posts by Tags"
$readmeContent += ""

foreach ($groupName in $tagGroups.Keys) {
    $groupTags = $tagGroups[$groupName]
    $groupPosts = @()
    
    foreach ($tag in $groupTags) {
        if ($tags[$tag]) {
            $groupPosts += $tags[$tag]
        }
    }
    
    if ($groupPosts.Count -gt 0) {
        $readmeContent += "### $groupName"
        $uniquePosts = Sort-InvariantText -Items $groupPosts -Key { param($post) $post.title } -Unique
        foreach ($post in $uniquePosts) {
            $readmeContent += "- [$($post.title)]($($post.RelativePath))"
        }
        $readmeContent += ""
    }
}

# Blog stats
$allCategories = @()
foreach ($post in $posts) {
    if ($post.categories) {
        $allCategories += if ($post.categories -is [array]) { $post.categories } else { @($post.categories) }
    }
}
$uniqueCategories = Sort-InvariantText -Items $allCategories -Unique
$latestPost = $sortedPosts | Select-Object -First 1

$readmeContent += "## Blog Stats"
$readmeContent += ""
$readmeContent += "- **Total Posts:** $($posts.Count)"
$readmeContent += "- **Categories:** $($uniqueCategories.Count) ($($uniqueCategories -join ', '))"
if ($latestPost) {
    $readmeContent += "- **Most Recent:** $(Format-BlogDate -DateString $latestPost.created)"
}
$readmeContent += ""

# Add footer sections
$readmeContent += "## About This Blog"
$readmeContent += ""
$readmeContent += "This blog focuses on:"
$readmeContent += "- **Deep Technical Dives**: Thorough investigations into complex problems"
$readmeContent += "- **Real-World Debugging**: Actual troubleshooting experiences from development work"
$readmeContent += "- **Architecture Insights**: Analysis of design patterns, flaws, and improvements"
$readmeContent += "- **Developer Tools**: Exploration of development tooling and best practices"
$readmeContent += ""
$readmeContent += "## Search and Navigation"
$readmeContent += ""
$readmeContent += "All blog posts are written in Markdown and include comprehensive frontmatter with:"
$readmeContent += "- **Categories**: High-level topic groupings"
$readmeContent += "- **Tags**: Specific technology and concept tags"
$readmeContent += "- **Keywords**: SEO and searchability terms"
$readmeContent += "- **Status**: Draft, review, published tracking"
$readmeContent += "- **Dates**: Created and modified timestamps"
$readmeContent += ""
$readmeContent += "## Connect"
$readmeContent += ""
$readmeContent += "Feel free to open issues or discussions if you have questions about any of the blog posts or want to suggest topics for future articles."
$readmeContent += ""
$readmeContent += "## Automation"
$readmeContent += ""
$readmeContent += "This blog index is automatically regenerated when new posts are pushed to the repository, using GitHub Actions."
$readmeContent += "The workflow runs the `scripts/Rebuild-BlogIndex.ps1` PowerShell script to parse all markdown files and rebuild this index."
$readmeContent += ""
$readmeContent += "---"
$readmeContent += ""
$readmeContent += "*This blog is maintained as a Git repository to track changes, encourage collaboration, and provide version history for all content.*"

# Write README.md
# Written through .NET rather than Set-Content: -Encoding UTF8 writes a byte order mark under Windows
# PowerShell 5.1 and none under pwsh 7, and Set-Content ends the file with the platform's newline.
# .NET needs a full path, because its current directory isn't PowerShell's current location.
$readmePath = Join-Path -Path $Path -ChildPath "README.md"
$readmeFullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($readmePath)
[System.IO.File]::WriteAllText($readmeFullPath, ($readmeContent -join "`n") + "`n", (New-Object System.Text.UTF8Encoding $false))

Write-Host "Blog index rebuilt successfully!" -ForegroundColor Green
Write-Host "Generated index for $($posts.Count) blog post(s)" -ForegroundColor Green
Write-Host "README.md updated at: $readmePath" -ForegroundColor Green 