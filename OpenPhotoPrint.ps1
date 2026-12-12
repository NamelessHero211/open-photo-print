param([switch]$SelfTest)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Windows.Forms,System.Drawing
$root = $PSScriptRoot
$providers = [ordered]@{
    'Proton Drive' = 'https://drive.proton.me/'
    'Google Drive' = 'https://drive.google.com/'
    'OneDrive' = 'https://onedrive.live.com/'
    'Dropbox' = 'https://www.dropbox.com/home'
    'Box' = 'https://app.box.com/'
    'iCloud Drive' = 'https://www.icloud.com/iclouddrive/'
}
$config = Join-Path $env:LOCALAPPDATA 'OpenPhotoPrint/cloud.json'
$folders = @{}
if (Test-Path -LiteralPath $config) {
    try {
        $saved = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json
        foreach ($p in $saved.PSObject.Properties) { $folders[$p.Name] = [string]$p.Value }
    } catch { Write-Warning 'Could not read saved cloud folders.' }
}
function Get-Connection($q) {
    if (!$q) { return 'Status unavailable' }
    if ($q.WorkOffline -or $q.PrinterStatus -eq 7 -or $q.ExtendedPrinterStatus -eq 7) { return 'Offline' }
    if ($q.PrinterStatus -in 3,4,5 -or $q.ExtendedPrinterStatus -in 3,4,5,10,12,13,14,15) { return 'Online' }
    return 'Status unavailable'
}
function Get-SupplyPercent($level,$capacity) {
    if ($capacity -gt 0 -and $level -ge 0 -and $level -le $capacity) { [int][Math]::Round(100.0 * $level / $capacity) }
}
function Get-Ink($q) {
    if (!$q) { return }
    $port = Get-PrinterPort -Name $q.PortName -ErrorAction SilentlyContinue
    if (!$port.PrinterHostAddress -or !$port.SNMPEnabled -or !$port.SNMPCommunity) { return }
    $snmp = New-Object -ComObject OlePrn.OleSNMP
    try {
        $snmp.Open($port.PrinterHostAddress,$port.SNMPCommunity,0,600)
        $device = [Math]::Max(1,[int]$port.SNMPDevIndex)
        $table = '43.11.1.1'
        for ($i=1; $i -le 32; $i++) {
            try {
                $kind = [int]$snmp.Get("1.3.6.1.2.1.$table.5.$device.$i")
                if ($kind -notin 3,5,6,21) { continue }
                $prefix = "1.3.6.1.2.1.$table"
                $name = [string]$snmp.Get("$prefix.6.$device.$i")
                $capacity = [int]$snmp.Get("$prefix.8.$device.$i")
                $level = [int]$snmp.Get("$prefix.9.$device.$i")
                $percent = Get-SupplyPercent $level $capacity
                if ($null -ne $percent) { "$name   $percent%" }
            } catch { break }
        }
    } finally { try { $snmp.Close() } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($snmp) } }
}
function New-View($file) {
    $xml = [xml](Get-Content -LiteralPath (Join-Path $root $file) -Raw)
    [Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($xml))
}
$win = New-View 'Dashboard.xaml'
function UI($name) { $win.FindName($name) }
$tiles = [ordered]@{'Print Document'=0xE8A5;'Print Photo'=0xEB9F;'Scan'=0xE294;'Enhanced Scan'=0xE773;'Cloud'=0xE753}
function Show-Document($folder) {
    $pick = [Microsoft.Win32.OpenFileDialog]::new()
    $pick.Filter = 'Documents|*.pdf;*.xps;*.docx;*.odt;*.rtf;*.txt'
    if ($folder) { $pick.InitialDirectory = $folder }
    if (!$pick.ShowDialog($win)) { return }
    if ([IO.Path]::GetExtension($pick.FileName) -notin '.pdf','.xps','.docx','.odt','.rtf','.txt') { throw 'Select a supported document.' }
    # The associated reader handles document layout and its own print dialog.
    [void][Diagnostics.Process]::Start([Diagnostics.ProcessStartInfo]@{FileName=$pick.FileName;UseShellExecute=$true;Verb='open'})
    [void][Windows.MessageBox]::Show($win,'In the document reader, press Ctrl+P and choose your printer.','Print Document')
}
function Show-Scan([bool]$advanced,[string]$folder) {
    $wia = New-Object -ComObject WIA.CommonDialog
    try {
        # Common UI gives enhanced scan access to the scanner driver's settings.
        $image = $wia.ShowAcquireImage(1,0,0,'{B96B3CAF-0728-11D3-9D7B-0000F81EF32E}',$false,$advanced,$false)
        if (!$image) { return }
        $save = [Microsoft.Win32.SaveFileDialog]::new()
        $ext = $image.FileExtension
        $save.Filter = "Scanned image (*.$ext)|*.$ext"
        $save.FileName = 'Scan-' + (Get-Date -Format yyyyMMdd-HHmmss)
        if ($folder) { $save.InitialDirectory = $folder }
        if ($save.ShowDialog($win)) {
            $bytes = [byte[]]$image.FileData.BinaryData
            [IO.File]::WriteAllBytes($save.FileName,$bytes)
        }
    } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($wia) }
}
function Show-Photo($folder) {
    & (Join-Path $root 'Photo.ps1') -PrinterName ([string](UI Printer).SelectedItem) -InitialDirectory $folder
}
function New-ProviderLaunch([string]$name) {
    if (!$providers.Contains($name)) { throw 'Select a cloud provider first.' }
    return [Diagnostics.ProcessStartInfo]@{
        FileName = [string]$providers[$name]
        Verb = 'open'
        UseShellExecute = $true
    }
}
function Show-Cloud([switch]$TestLinks) {
    $dialog = New-View 'Cloud.xaml'
    if (!$TestLinks) { $dialog.Owner = $win }
    $provider = $dialog.FindName('Provider')
    $path = $dialog.FindName('Folder')
    foreach ($key in $providers.Keys) { [void]$provider.Items.Add($key) }
    $provider.add_SelectionChanged({
        $current = $folders[[string]$provider.SelectedItem]
        $path.Text = if ($current) { $current } else { 'Choose the folder your cloud app syncs on this PC.' }
        foreach ($control in 'Photo','Document','Scan') { $dialog.FindName($control).IsEnabled = [bool]$current }
    })
    $provider.SelectedIndex = 0
    $website = $dialog.FindName('Website')
    $website.add_Click({
        try {
            $launch = New-ProviderLaunch ([string]$provider.SelectedItem)
            if ($TestLinks) { $website.Tag = $launch; return }
            [void][Diagnostics.Process]::Start($launch)
        } catch {
            [void][Windows.MessageBox]::Show($dialog,("Windows could not open the default browser. Copy the website address below into your browser." + [Environment]::NewLine + $_.Exception.Message),'Open provider website')
        }
    })
    $address = $dialog.FindName('Address')
    $provider.add_SelectionChanged({ $address.Text = $providers[[string]$provider.SelectedItem] })
    $address.Text = $providers[[string]$provider.SelectedItem]
    if ($TestLinks) {
        foreach ($name in $providers.Keys) {
            $provider.SelectedItem = $name
            $website.Tag = $null
            $website.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            if (!$website.Tag.UseShellExecute -or $website.Tag.FileName -ne $providers[$name] -or $address.Text -ne $providers[$name]) {
                throw "Website button failed for $name"
            }
        }
        return
    }
    $dialog.FindName('Link').add_Click({
        $pick = [Windows.Forms.FolderBrowserDialog]::new()
        try {
            if ($pick.ShowDialog() -ne 'OK') { return }
            $folders[[string]$provider.SelectedItem] = $pick.SelectedPath
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($config)) | Out-Null
            [IO.File]::WriteAllText($config,($folders | ConvertTo-Json))
            $path.Text = $pick.SelectedPath
            foreach ($control in 'Photo','Document','Scan') { $dialog.FindName($control).IsEnabled = $true }
        } catch { [void][Windows.MessageBox]::Show($_.Exception.Message) } finally { $pick.Dispose() }
    })
    foreach ($control in 'Photo','Document','Scan') {
        $dialog.FindName($control).add_Click({
            param($sender,$eventArgs)
            try {
                $dir = $folders[[string]$provider.SelectedItem]
                if (![IO.Directory]::Exists($dir)) { throw 'The linked folder is unavailable. Open your cloud sync app or choose another folder.' }
                switch ($sender.Name) { Photo { Show-Photo $dir }; Document { Show-Document $dir }; Scan { Show-Scan $false $dir } }
            } catch { [void][Windows.MessageBox]::Show($_.Exception.Message) }
        })
    }
    [void]$dialog.ShowDialog()
}
$colors = '#7546A8','#D96934','#15826E','#286F97','#576FB9'
$i=0
foreach ($title in $tiles.Keys) {
    $button = [Windows.Controls.Button]::new()
    $button.Tag = $title
    $button.Style = $win.Resources['Tile']
    [Windows.Automation.AutomationProperties]::SetName($button,$title)
    $stack = [Windows.Controls.StackPanel]::new()
    $icon = [Windows.Controls.TextBlock]::new()
    $icon.FontFamily = 'Segoe MDL2 Assets'
    $icon.Text = [char]$tiles[$title]
    $icon.HorizontalAlignment = 'Center'
    $icon.FontSize = 40
    $icon.Foreground = $colors[$i++]
    $label = [Windows.Controls.TextBlock]::new()
    $label.Text = $title
    $label.Margin = '0,14,0,0'
    $label.FontSize = 16
    $label.FontWeight = 'SemiBold'
    [void]$stack.Children.Add($icon)
    [void]$stack.Children.Add($label)
    $button.Content = $stack
    $button.add_Click({
        param($sender,$eventArgs)
        try {
            switch ($sender.Tag) {
                'Print Photo' { Show-Photo '' }
                'Print Document' { Show-Document '' }
                'Scan' { Show-Scan $false '' }
                'Enhanced Scan' { Show-Scan $true '' }
                'Cloud' { Show-Cloud }
            }
        } catch { [void][Windows.MessageBox]::Show($win,$_.Exception.Message,[string]$sender.Tag) }
    })
    [void](UI Tiles).Children.Add($button)
}
(UI Product).Source = [Windows.Media.Imaging.BitmapImage]::new([uri](Join-Path $root 'printer.png'))
function Update-Device {
    $name = [string](UI Printer).SelectedItem
    $q = $null
    if ($name) { $q = Get-CimInstance Win32_Printer -ErrorAction SilentlyContinue | Where-Object Name -eq $name | Select-Object -First 1 }
    $state = Get-Connection $q
    (UI Status).Text = if (!$name) { 'No printer installed' } else { $state }
    (UI Indicator).Fill = switch ($state) { Online { '#18815C' }; Offline { '#C25443' }; default { '#83939B' } }
    $levels = if ($state -ne 'Offline') { try { Get-Ink $q } catch { } }
    (UI Ink).Text = if ($levels) { $levels -join [Environment]::NewLine } elseif ($q.DetectedErrorState -eq 5) { 'Low ink or toner' } elseif ($q.DetectedErrorState -eq 6) { 'Ink or toner empty' } else { 'Levels unavailable' }
}
function Refresh-Printers {
    $combo = UI Printer
    $selected = [string]$combo.SelectedItem
    $combo.Items.Clear()
    foreach ($name in [Drawing.Printing.PrinterSettings]::InstalledPrinters) { [void]$combo.Items.Add($name) }
    if (!$combo.Items.Contains($selected)) { $selected = [Drawing.Printing.PrinterSettings]::new().PrinterName }
    if ($combo.Items.Contains($selected)) { $combo.SelectedItem = $selected } elseif ($combo.Items.Count) { $combo.SelectedIndex = 0 }
    if (!$combo.Items.Count) { Update-Device }
}
(UI Printer).add_SelectionChanged({ Update-Device })
(UI Refresh).add_Click({ Refresh-Printers })
if ($SelfTest) {
    & (Join-Path $root 'Photo.ps1') -SelfTest
    if ((Get-Connection @{WorkOffline=$true;PrinterStatus=3}) -ne 'Offline' -or (Get-Connection @{PrinterStatus=3}) -ne 'Online' -or (Get-Connection $null) -ne 'Status unavailable') { throw 'Status mapping failed' }
    if ((Get-SupplyPercent 10 40) -ne 25 -or $null -ne (Get-SupplyPercent -3 100)) { throw 'Supply conversion failed' }
    if ((UI Tiles).Children.Count -ne 5 -or !(New-View 'Cloud.xaml').FindName('Provider')) { throw 'Dashboard controls missing' }
    Show-Cloud -TestLinks
    Write-Output 'Dashboard, cloud view, printer status and ink checks passed.'
    return
}
$win.add_ContentRendered({ Refresh-Printers })
[void]$win.ShowDialog()



