[String[]]$desktopShortcuts = @(
    "$envCommonDesktop\FluxDiag 2.10.0.lnk"
    "$envCommonDesktop\FluxDiag Reader 2.40.1.lnk"
)

ForEach ($shortcut in $desktopShortcuts) {
    If (Test-Path -LiteralPath $shortcut -PathType Leaf) {
        Write-InstallLog "Removing desktop shortcut: [$shortcut]"
        Remove-ADTFile -Path $shortcut
    } Else {
        Write-InstallLog "Desktop shortcut not found, skipping: [$shortcut]" -Level 'WARN'
    }
}
