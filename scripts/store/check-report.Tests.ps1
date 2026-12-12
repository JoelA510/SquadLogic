$ErrorActionPreference = 'Stop'
$check = Join-Path $PSScriptRoot 'check-report.ps1'
$sample = '<REPORT OVERALL_RESULT="PASS" PARTIAL_RUN="FALSE"><REQUIREMENTS><REQUIREMENT><TEST><RESULT>PASS</RESULT></TEST></REQUIREMENT></REQUIREMENTS></REPORT>'
& $check -Report $sample
foreach ($bad in @(
    $sample.Replace('FALSE','TRUE'),
    $sample.Replace('"PASS"','"WARNING"'),
    $sample.Replace('"PASS"','"FAIL"'),
    $sample.Replace('<TEST><RESULT>PASS</RESULT></TEST>',''),
    $sample.Replace('<RESULT>PASS</RESULT>',''),
    $sample.Replace('</TEST>', '</TEST><TEST><RESULT>FAIL</RESULT></TEST>'),
    $sample.Replace('OVERALL_RESULT','RESULT')
)) {
    try { & $check -Report $bad }
    catch {
        if ($_.Exception.Message -notmatch '^(Investigate AppCert|Inconclusive AppCert|Missing AppCert)') { throw }
        continue
    }
    throw 'Accepted an incomplete or failed report.'
}
Write-Host 'Rejected seven invalid AppCert reports.'
