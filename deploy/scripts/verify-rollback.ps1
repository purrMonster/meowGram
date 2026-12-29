$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$project = 'meowgram-rollback-' + [guid]::NewGuid().ToString('N')
$scratch = Join-Path $tempRoot $project
$compose = Join-Path $repo 'deploy/rollback.compose.yml'
New-Item -ItemType Directory -Path $scratch | Out-Null
try {
 # 0.1.1 and 0.2.0, first released as 1.1.0 and 2.0.0.
 foreach ($release in @(@{Context='previous'; Commit='6269dcdba49e07ee422218a3792ed625be9b2a64'}, @{Context='r2'; Commit='be15cec6ceed2cb4a21b69cfe5e4548d2bfd818c'})) {
  $context = Join-Path $scratch $release.Context
  $archive = Join-Path $scratch ($release.Context + '.tar')
  New-Item -ItemType Directory -Path $context | Out-Null
  git -C $repo archive --format=tar --output=$archive $release.Commit server
  if ($LASTEXITCODE -ne 0) { throw "Cannot export $($release.Commit)." }
  tar -xf $archive -C $context
  if ($LASTEXITCODE -ne 0) { throw "Cannot extract $($release.Commit)." }
 }
 docker build --build-context "previous=$(Join-Path $scratch 'previous')" --build-context "r2=$(Join-Path $scratch 'r2')" -f "$repo/deploy/rollback/Dockerfile" -t meowgram-rollback:verification $repo
 if ($LASTEXITCODE -ne 0) { throw 'Rollback fixture build failed.' }
 foreach ($zone in 'UTC','Asia/Kolkata') {
  docker compose -p $project -f $compose run --rm -e "TZ=$zone" rollback
  if ($LASTEXITCODE -ne 0) { throw "Rollback drill failed ($zone)." }
  docker compose -p $project -f $compose down --volumes --remove-orphans
  if ($LASTEXITCODE -ne 0) { throw 'Rollback scratch cleanup failed.' }
 }
} finally {
 try {
  docker compose -p $project -f $compose down --volumes --remove-orphans
  if ($LASTEXITCODE -ne 0) { throw 'Rollback scratch cleanup failed.' }
 } finally {
  # Check the final absolute path is one generated child of this temp root.
  # GetRelativePath handles Windows and POSIX separators in PowerShell Core.
  $resolved = [IO.Path]::GetFullPath($scratch)
  $relative = [IO.Path]::GetRelativePath($tempRoot, $resolved)
  if ($relative -notmatch '^meowgram-rollback-[0-9a-f]{32}$') { throw 'Unsafe cleanup path.' }
  Remove-Item -LiteralPath $resolved -Recurse -Force
 }
}
