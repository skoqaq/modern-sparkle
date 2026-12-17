# PSScriptAnalyzer settings for this repository.
#
# Run it explicitly, for example:
#   Invoke-ScriptAnalyzer -Path src\*.ps1,Native\tools\*.ps1 -Settings .\PSScriptAnalyzerSettings.psd1
#
@{
    Severity = @('Error', 'Warning')

    ExcludeRules = @(
        # Console progress output in build and packaging scripts is intentional;
        # these scripts are run from a terminal, not imported as a library.
        'PSAvoidUsingWriteHost'

        # PSUseBOMForUnicodeEncodedFile only matters for Windows PowerShell 5.1.
        # The scripts that contain non-ASCII text are #Requires -Version 7.0 test
        # tooling, which reads UTF-8 without BOM correctly. Every script that
        # ships to end users stays pure ASCII.
        'PSUseBOMForUnicodeEncodedFile'
    )
}
