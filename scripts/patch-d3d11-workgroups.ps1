param([Parameter(Mandatory)][string]$SourceDir)

$ErrorActionPreference = 'Stop'
# On the Windows x64 MSVC ABI pl_alloc can return 8-byte aligned memory
# under NDEBUG. Only the constant buffer size must be a multiple of 16.
# Remove this workaround once the upstream release passes the WARP test
# without it. Keep the test even after retiring the patch.
$path = Join-Path $SourceDir 'src/d3d11/gpu.h'
$source = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $path).Path)
$member = '    alignas(CBUF_ELEM) uint32_t num_wgs[3];'
$assertion = 'pl_static_assert(sizeof(struct d3d_num_workgroups_buf) == CBUF_ELEM);'
if (-not $source.Contains($member)) {
    if ($source -match 'alignas\s*\([^)]*\)\s*uint32_t\s+num_wgs') {
        throw 'The upstream D3D11 workgroup layout changed. Review the alignment patch.'
    }
    if ($source.Contains($assertion)) { return 'already present' }
    Write-Warning 'The affected workgroup declaration is absent. Verify upstream and retire the patch if fixed.'
    return 'upstream layout changed, patch skipped'
}

$newline = if ($source.Contains("`r`n")) { "`r`n" } else { "`n" }
$before = @('struct d3d_num_workgroups_buf {', $member, '};') -join $newline
$after = @(
    'struct d3d_num_workgroups_buf {',
    '    uint32_t num_wgs[3];',
    '    uint32_t padding;',
    '};',
    '',
    $assertion
) -join $newline
if (-not $source.Contains($before)) {
    throw 'Unexpected d3d_num_workgroups_buf definition. Review the alignment patch.'
}
[IO.File]::WriteAllText((Resolve-Path -LiteralPath $path).Path, $source.Replace($before, $after))
return 'applied'
