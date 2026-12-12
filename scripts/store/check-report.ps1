# AppCert can exit successfully while the XML reports a failure or a partial run.
param([Parameter(Mandatory)][xml]$Report)
$ErrorActionPreference = 'Stop'
$root = $Report.DocumentElement
$overall = $root.GetAttribute('OVERALL_RESULT')
$partial = $root.GetAttribute('PARTIAL_RUN')
$tests = @($root.SelectNodes('REQUIREMENTS/REQUIREMENT/TEST'))
if ($root.LocalName -cne 'REPORT' -or $overall -notin @('PASS','WARNING','FAIL') -or
    $partial -notin @('TRUE','FALSE','0','1') -or !$tests.Count) {
    throw 'Inconclusive AppCert report. Check the report format.'
}
$results = foreach ($test in $tests) {
    $result = $test.SelectSingleNode('RESULT')
    if (!$result -or !$result.InnerText.Trim()) { throw 'Missing AppCert test result.' }
    $result.InnerText.Trim()
}
Write-Host "AppCert overall $overall, partial $partial, tests $($tests.Count)"
foreach ($group in $results | Group-Object) {
    if ($group.Name -match '^[a-zA-Z _-]{1,30}$') { Write-Host "AppCert $($group.Name) = $($group.Count)" }
}
if ($overall -ne 'PASS' -or $partial -in @('TRUE','1') -or !($results -eq 'PASS') -or ($results -match 'FAIL')) {
    throw 'Investigate AppCert results before submission.'
}
