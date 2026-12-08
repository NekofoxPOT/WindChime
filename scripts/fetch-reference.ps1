<#
.SYNOPSIS
    拉取铃音 LinMusic 参考实现（HarmonyOS 原版）到 reference/LinMusic。

.DESCRIPTION
    本仓库不嵌入该工程：它是独立 git 仓库（sha1），而本仓库为 sha256，
    git 不允许跨哈希算法引用子模块。此脚本用普通 clone 拉到被 .gitignore
    忽略的 reference/LinMusic/，不污染 git status。

.EXAMPLE
    .\scripts\fetch-reference.ps1
#>
[CmdletBinding()]
param(
    [string]$Url = 'https://github.com/Nekofox-POT/LinMusic.git',
    [string]$Commit = '7f3511ac1436e521364dd439905e9f62b8e587d3',
    [string]$Target = (Join-Path $PSScriptRoot '..\reference\LinMusic')
)

$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$target = [System.IO.Path]::GetFullPath($Target)

if (Test-Path -LiteralPath $target) {
    Write-Host "已存在: $target" -ForegroundColor Yellow
    Write-Host "如需更新，先删除该目录再重跑本脚本。" -ForegroundColor Yellow
    exit 0
}

Write-Host "克隆 $Url" -ForegroundColor Cyan
Write-Host "  -> $target"
git clone $Url $target
if ($LASTEXITCODE -ne 0) { throw "git clone 失败" }

Write-Host "检出 $Commit" -ForegroundColor Cyan
git -C $target checkout $Commit
if ($LASTEXITCODE -ne 0) { throw "git checkout 失败" }

Write-Host "完成。参考实现位于: $target" -ForegroundColor Green
