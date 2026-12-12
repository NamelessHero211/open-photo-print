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
function Write-IppAttribute($writer,[byte]$tag,[string]$name,[string]$value) {
    $writer.Write($tag)
    foreach ($field in $name,$value) {
        $bytes = [Text.Encoding]::UTF8.GetBytes($field)
        $writer.Write([byte]($bytes.Length -shr 8))
        $writer.Write([byte]($bytes.Length -band 255))
        $writer.Write($bytes)
    }
}
function Read-IppAttributes([byte[]]$response) {
    if ($response.Length -lt 9 -or $response[2] -ne 0 -or $response[7] -ne 1) { return @{} }
    $attrs = @{}
    $offset = 8
    $group = 0
    $name = ''
    while ($offset -lt $response.Length) {
        $tag = $response[$offset++]
        if ($tag -eq 3) { return $attrs }
        if ($tag -lt 16) { $group = $tag; $name = ''; continue }
        if ($offset + 2 -gt $response.Length) { break }
        $length = ([int]$response[$offset] -shl 8) + $response[$offset + 1]
        $offset += 2
        if ($offset + $length + 2 -gt $response.Length) { break }
        if ($length) { $name = [Text.Encoding]::UTF8.GetString($response,$offset,$length) }
        $offset += $length
        $length = ([int]$response[$offset] -shl 8) + $response[$offset + 1]
        $offset += 2
        if ($offset + $length -gt $response.Length) { break }
        if ($group -eq 4 -and $name) {
            $value = if ($tag -eq 0x21 -and $length -eq 4) {
                [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($response,$offset))
            } else { [Text.Encoding]::UTF8.GetString($response,$offset,$length) }
            if (!$attrs.ContainsKey($name)) { $attrs[$name] = [Collections.Generic.List[object]]::new() }
            $attrs[$name].Add($value)
        }
        $offset += $length
    }
    return @{}
}
function Convert-IppInk($attrs) {
    $levels = @($attrs['marker-levels'] | Where-Object { $null -ne $_ })
    $names = @($attrs['marker-names'])
    $types = @($attrs['marker-types'])
    $reported = for ($i = 0; $i -lt $levels.Count; $i++) {
        if ($levels[$i] -isnot [int] -or $levels[$i] -lt 0 -or $levels[$i] -gt 100) { continue }
        if ($types.Count -eq $levels.Count -and $types[$i] -and $types[$i] -notmatch '^(ink|ink-cartridge|inkCartridge|toner|toner-cartridge|tonerCartridge|unknown|other)$') { continue }
        $label = if ($names.Count -eq $levels.Count -and $names[$i]) { $names[$i] } else { "Supply $($i + 1)" }
        "$label   $($levels[$i])%"
    }
    if ($reported) { return $reported }
    $supplies = @($attrs['printer-supply'] | Where-Object { $_ })
    $descriptions = @($attrs['printer-supply-description'])
    for ($i = 0; $i -lt $supplies.Count; $i++) {
        $fields = @{}
        foreach ($pair in ($supplies[$i] -split ';')) {
            $parts = $pair.Split('=',2)
            if ($parts.Length -eq 2) { $fields[$parts[0].Trim()] = $parts[1].Trim() }
        }
        if ($fields['class'] -ne 'supplyThatIsConsumed' -or $fields['type'] -notmatch '^(ink|inkCartridge|toner|tonerCartridge)$') { continue }
        $level = 0
        $capacity = 0
        if ([int]::TryParse($fields['level'],[ref]$level) -and [int]::TryParse($fields['maxcapacity'],[ref]$capacity)) {
            $percent = Get-SupplyPercent $level $capacity
            if ($null -ne $percent) {
                $label = if ($descriptions.Count -eq $supplies.Count -and $descriptions[$i]) { $descriptions[$i] } else { "Supply $($i + 1)" }
                "$label   $percent%"
            }
        }
    }
}
function Get-IppInk([string]$address) {
    $endpoint = [UriBuilder]::new('http',$address,631,'/ipp/print').Uri
    $printerUri = [UriBuilder]::new('ipp',$address,631,'/ipp/print').Uri.AbsoluteUri
    $memory = [IO.MemoryStream]::new()
    $writer = [IO.BinaryWriter]::new($memory)
    try {
        $writer.Write([byte[]]@(1,1,0,11,0,0,0,1,1))
        Write-IppAttribute $writer 0x47 'attributes-charset' 'utf-8'
        Write-IppAttribute $writer 0x48 'attributes-natural-language' 'en'
        Write-IppAttribute $writer 0x45 'printer-uri' $printerUri
        $name = 'requested-attributes'
        foreach ($attribute in 'marker-levels','marker-names','marker-types','printer-supply','printer-supply-description') {
            Write-IppAttribute $writer 0x44 $name $attribute
            $name = ''
        }
        $writer.Write([byte]3)
        $payload = $memory.ToArray()
    } finally { $writer.Dispose() }
    $request = [Net.HttpWebRequest]::Create($endpoint)
    $request.Method = 'POST'
    $request.ContentType = 'application/ipp'
    $request.ContentLength = $payload.Length
    $request.Timeout = 1800
    $request.ReadWriteTimeout = 1800
    $request.AllowAutoRedirect = $false
    $request.Proxy = $null
    $stream = $request.GetRequestStream()
    try { $stream.Write($payload,0,$payload.Length) } finally { $stream.Dispose() }
    $reply = $request.GetResponse()
    try {
        if ($reply.ContentType -notmatch '^application/ipp(?:;|$)') { return }
        $data = $reply.GetResponseStream()
        $bytes = [IO.BinaryReader]::new($data)
        try { $packet = $bytes.ReadBytes(65537) } finally { $bytes.Dispose() }
        if ($packet.Length -le 65536) { Convert-IppInk (Read-IppAttributes $packet) }
    } finally { $reply.Dispose() }
}
function Get-Ink($q) {
    if (!$q) { return }
    $port = Get-PrinterPort -Name $q.PortName -ErrorAction SilentlyContinue
    $address = [string]$port.PrinterHostAddress
    if (!$address) { return }
    try {
        $levels = Get-IppInk $address
        if ($levels) { return $levels }
    } catch { Write-Verbose "IPP ink query failed: $($_.Exception.Message)" }
    if (!$port.SNMPEnabled -or !$port.SNMPCommunity) { return }
    $snmp = New-Object -ComObject OlePrn.OleSNMP
    try {
        $snmp.Open($port.PrinterHostAddress,$port.SNMPCommunity,0,600)
        $device = [Math]::Max(1,[int]$port.SNMPIndex)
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
$tiles = [ordered]@{'Print Document'=0xE8A5;'Print Photo'=0xEB9F;'Scan'=0xE294;'Enhanced Scan'=0xE773;'Cloud'=0xE753;'Maintenance'=0xE90F}
function New-PrinterPreferencesLaunch([string]$printerName) {
    if ([string]::IsNullOrWhiteSpace($printerName)) { throw 'Select an installed printer first.' }
    # Quote the queue as a single Windows command-line argument.
    $escapedName = $printerName -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1'
    [Diagnostics.ProcessStartInfo]@{
        FileName = [IO.Path]::Combine([Environment]::SystemDirectory,'rundll32.exe')
        Arguments = 'printui.dll,PrintUIEntry /e /n "' + $escapedName + '"'
        UseShellExecute = $false
    }
}
function Show-Maintenance {
    $printerName = [string](UI Printer).SelectedItem
    if (!$printerName) { throw 'Select an installed printer first.' }
    $queue = Get-CimInstance Win32_Printer -ErrorAction SilentlyContinue |
        Where-Object Name -eq $printerName | Select-Object -First 1

    if ($printerName -match '\bCanon\b' -or $queue.DriverName -match '\bCanon\b') {
        $assistant = Get-StartApps -Name '*IJ Printer Assistant Tool*' -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($assistant.AppID) {
            # Resolve the installed Start menu entry through the Windows shell.
            $launch = [Diagnostics.ProcessStartInfo]@{
                FileName = 'shell:AppsFolder\' + $assistant.AppID
                UseShellExecute = $true
            }
            $process = [Diagnostics.Process]::Start($launch)
            if ($process) { $process.Dispose() }
            return
        }
    }

    $launch = New-PrinterPreferencesLaunch $printerName
    [void][Windows.MessageBox]::Show($win,
        'Look for a Maintenance or Utility tab in the driver window. Available tools depend on your printer driver.',
        'Printer maintenance')
    $process = [Diagnostics.Process]::Start($launch)
    if ($process) { $process.Dispose() }
}
function Show-Document([string]$folder, [Windows.Window]$owner = $win) {
    $pick = [Microsoft.Win32.OpenFileDialog]::new()
    $pick.Filter = 'Documents|*.pdf;*.xps;*.docx;*.odt;*.rtf;*.txt'
    if ($folder) { $pick.InitialDirectory = $folder }
    if (!$pick.ShowDialog($owner)) { return }
    if ([IO.Path]::GetExtension($pick.FileName) -notin '.pdf','.xps','.docx','.odt','.rtf','.txt') { throw 'Select a supported document.' }

    $settings = New-View 'Document.xaml'
    $settings.Owner = $owner
    $name = $settings.FindName('DocumentName')
    $name.Text = [IO.Path]::GetFileName($pick.FileName)
    $name.ToolTip = $pick.FileName
    $printerList = $settings.FindName('DocumentPrinter')
    $preferences = $settings.FindName('Preferences')
    foreach ($queue in [Drawing.Printing.PrinterSettings]::InstalledPrinters) {
        [void]$printerList.Items.Add($queue)
    }
    if ($printerList.Items.Count) {
        $printerList.SelectedIndex = 0
        $selected = [string](UI Printer).SelectedItem
        if ($printerList.Items.Contains($selected)) { $printerList.SelectedItem = $selected }
    } else {
        $printerList.IsEnabled = $false
        $preferences.IsEnabled = $false
        $printerList.ToolTip = 'No Windows printers are installed.'
    }
    $preferences.add_Click({
        try {
            $launch = New-PrinterPreferencesLaunch ([string]$printerList.SelectedItem)
            $process = [Diagnostics.Process]::Start($launch)
            if ($process) { $process.Dispose() }
        } catch { [void][Windows.MessageBox]::Show($settings,$_.Exception.Message,'Printer preferences') }
    })
    $settings.FindName('OpenDocument').add_Click({ $settings.DialogResult = $true })
    if ($settings.ShowDialog()) {
        $launch = [Diagnostics.ProcessStartInfo]@{FileName=$pick.FileName;UseShellExecute=$true;Verb='open'}
        $process = [Diagnostics.Process]::Start($launch)
        if ($process) { $process.Dispose() }
    }
}

function Invoke-ScannerRequest([uri]$uri,[string]$method='GET',[string]$body,[int]$timeout=4000) {
    $request = [Net.HttpWebRequest]::Create($uri)
    $request.Method = $method
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $request.Timeout = $request.ReadWriteTimeout = $timeout
    if ($body) {
        $payload = [Text.Encoding]::UTF8.GetBytes($body)
        $request.ContentType = 'application/xml; charset=utf-8'
        $request.ContentLength = $payload.Length
        $stream = $request.GetRequestStream()
        try { $stream.Write($payload,0,$payload.Length) } finally { $stream.Dispose() }
    }
    $reply = $request.GetResponse()
    try {
        if ([int]$reply.StatusCode -notin 200,201,202,204) { throw 'The scanner returned an unexpected response.' }
        $location = $reply.Headers['Location']
        $reader = [IO.BinaryReader]::new($reply.GetResponseStream())
        try {
            $limit = if ($uri.AbsolutePath -like '*/NextDocument') { 48MB } else { 512KB }
            $bytes = $reader.ReadBytes($limit + 1)
            if ($bytes.Length -gt $limit) { throw 'The scan response exceeds the size limit.' }
        } finally { $reader.Dispose() }
        @{ Location = $location; Bytes = $bytes }
    } finally { $reply.Dispose() }
}
function Get-NetworkScanner {
    $name = [string](UI Printer).SelectedItem
    if (!$name) { return }
    try {
        $queue = Get-CimInstance Win32_Printer -ErrorAction Stop | Where-Object Name -eq $name | Select-Object -First 1
        if (!$queue.PortName) { return }
        $port = Get-PrinterPort -Name $queue.PortName -ErrorAction Stop
        if (!$port.PrinterHostAddress) { return }
        $baseUri = [UriBuilder]::new('http',[string]$port.PrinterHostAddress,80,'/eSCL/').Uri
        $response = Invoke-ScannerRequest ([uri]::new($baseUri,'ScannerCapabilities'))
        $xml = [xml][Text.Encoding]::UTF8.GetString($response.Bytes)
        $ns = [Xml.XmlNamespaceManager]::new($xml.NameTable)
        $ns.AddNamespace('scan','http://schemas.hp.com/imaging/escl/2011/05/03')
        $platen = $xml.SelectSingleNode('/scan:ScannerCapabilities/scan:Platen/scan:PlatenInputCaps',$ns)
        if (!$platen -or !$platen.SelectSingleNode(".//*[text()='image/jpeg']") -or
            !$platen.SelectSingleNode(".//scan:ColorMode[text()='RGB24']",$ns) -or
            !$platen.SelectSingleNode(".//scan:DiscreteResolution[scan:XResolution=300 and scan:YResolution=300]",$ns)) { return }
        $width = [int]$platen.SelectSingleNode('scan:MaxWidth',$ns).InnerText
        $height = [int]$platen.SelectSingleNode('scan:MaxHeight',$ns).InnerText
        if ($width -gt 0 -and $height -gt 0) {
            @{
                Uri = $baseUri; Width = $width; Height = $height
                NativePdf = [bool]$platen.SelectSingleNode(".//*[text()='application/pdf']")
            }
        }
    } catch { Write-Verbose "Could not read network scanner: $($_.Exception.Message)" }
}
function Get-ScanDestination([Windows.Window]$owner,[string]$folder,[string]$extension) {
    $save = [Microsoft.Win32.SaveFileDialog]::new()
    $extension = $extension.TrimStart('.')
    $save.Title = 'Save scan'
    $save.AddExtension = $true
    $save.Filter = "Scanned image (*.$extension)|*.$extension|PDF document (*.pdf)|*.pdf|PDF (multiple pages) (*.pdf)|*.pdf"
    $save.FileName = 'Scan-' + (Get-Date -Format yyyyMMdd-HHmmss)
    if ($folder) { $save.InitialDirectory = $folder }
    if (!$save.ShowDialog($owner)) { return }
    $chosenExtension = [IO.Path]::GetExtension($save.FileName).TrimStart('.')
    if ($chosenExtension -notin $extension,'pdf') {
        throw "Choose a filename ending in .$extension or .pdf."
    }
    if ($save.FilterIndex -eq 3 -and $chosenExtension -ne 'pdf') { throw 'Use a .pdf filename for a multi-page scan.' }
    @{ Path = $save.FileName; Multiple = $save.FilterIndex -eq 3 }
}
function Save-ScanBytes([string]$destination,[byte[]]$bytes,[bool]$nativePdf=$false,[int]$dpi=0) {
    if ([IO.Path]::GetExtension($destination) -ne '.pdf') {
        [IO.File]::WriteAllBytes($destination,$bytes)
        return
    }
    if ($nativePdf) {
        if ($bytes.Length -lt 5 -or [Text.Encoding]::ASCII.GetString($bytes,0,5) -cne '%PDF-') {
            throw 'The scanner did not return a PDF file.'
        }
        [IO.File]::WriteAllBytes($destination,$bytes)
        return
    }
    if (!('PhotoPdf' -as [type])) {
        Add-Type -Path (Join-Path $root 'PhotoPdf.cs') -ReferencedAssemblies System.Drawing,System.Core
    }
    $stream = [IO.MemoryStream]::new($bytes)
    try {
        $scan = [Drawing.Image]::FromStream($stream,$true,$true)
        try {
            $xDpi = if ($dpi -gt 0) { $dpi } else { $scan.HorizontalResolution }
            $yDpi = if ($dpi -gt 0) { $dpi } else { $scan.VerticalResolution }
            if ($xDpi -le 0) { $xDpi = 300 }
            if ($yDpi -le 0) { $yDpi = 300 }
            $width = [Math]::Max(1,[int]($scan.Width * 100.0 / $xDpi))
            $height = [Math]::Max(1,[int]($scan.Height * 100.0 / $yDpi))
            $bitmap = [Drawing.Bitmap]::new($scan.Width,$scan.Height,[Drawing.Imaging.PixelFormat]::Format24bppRgb)
            try {
                $surface = [Drawing.Graphics]::FromImage($bitmap)
                try {
                    $surface.Clear([Drawing.Color]::White)
                    $surface.DrawImage($scan,[Drawing.Rectangle]::new(0,0,$scan.Width,$scan.Height),
                        0,0,$scan.Width,$scan.Height,[Drawing.GraphicsUnit]::Pixel)
                } finally { $surface.Dispose() }
                [PhotoPdf]::Save($destination,$bitmap,[Drawing.Size]::new($width,$height),
                    [Drawing.Rectangle]::new(0,0,$width,$height))
            } finally { $bitmap.Dispose() }
        } finally { $scan.Dispose() }
    } finally { $stream.Dispose() }
}
function Get-NetworkScan($scanner,[bool]$nativePdf=$false) {

    $format = if ($nativePdf) { 'application/pdf' } else { 'image/jpeg' }
    $settings = @"
<scan:ScanSettings xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03" xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm">
  <pwg:Version>2.0</pwg:Version>
  <pwg:ScanRegions><pwg:ScanRegion>
    <pwg:ContentRegionUnits>escl:ThreeHundredthsOfInches</pwg:ContentRegionUnits>
    <pwg:Width>$($scanner.Width)</pwg:Width><pwg:Height>$($scanner.Height)</pwg:Height>
    <pwg:XOffset>0</pwg:XOffset><pwg:YOffset>0</pwg:YOffset>
  </pwg:ScanRegion></pwg:ScanRegions>
  <pwg:InputSource>Platen</pwg:InputSource>
  <pwg:DocumentFormat>$format</pwg:DocumentFormat><scan:DocumentFormatExt>$format</scan:DocumentFormatExt>
  <scan:ColorMode>RGB24</scan:ColorMode><scan:XResolution>300</scan:XResolution><scan:YResolution>300</scan:YResolution>
</scan:ScanSettings>
"@
    $created = Invoke-ScannerRequest ([uri]::new($scanner.Uri,'ScanJobs')) 'POST' $settings 10000
    if (!$created.Location) { throw 'The scanner did not return a job location.' }
    $location = [uri]::new($scanner.Uri,[string]$created.Location)
    if ($location.AbsolutePath -notmatch '^/eSCL/ScanJobs/[^/]+/?$') { throw 'The scanner returned an invalid job location.' }
    # The scanner can return an IP address even when contacted by hostname. Keep all requests on the original endpoint.
    $job = [uri]::new($scanner.Uri,$location.AbsolutePath.TrimEnd('/'))
    try {
        $next = [uri]::new($job.AbsoluteUri + '/NextDocument')
        for ($attempt = 0; $attempt -lt 4; $attempt++) {
            try {
                $result = Invoke-ScannerRequest $next 'GET' -timeout 60000
                break
            } catch {
                $errorResponse = $_.Exception.GetBaseException().Response
                if (!$errorResponse -or [int]$errorResponse.StatusCode -ne 503 -or $attempt -eq 3) { throw }
                $errorResponse.Dispose()
                Start-Sleep -Milliseconds 350
            }
        }
        if (!$nativePdf -and ($result.Bytes.Length -lt 4 -or $result.Bytes[0] -ne 255 -or $result.Bytes[1] -ne 216)) {
            throw 'The scanner did not return a JPEG image.'
        }
        return ,$result.Bytes
    } finally {
        try { $null = Invoke-ScannerRequest $job 'DELETE' } catch { Write-Verbose 'Scanner job already closed or unavailable.' }
    }
}
function Open-CanonScanUtility([Windows.Window]$owner,[string]$folder) {
    $utility = Get-StartApps -ErrorAction SilentlyContinue |
        Where-Object { $_.AppID -match '\\Canon\\.*\\SCANUTILLA\.exe$' } | Select-Object -First 1
    if (!$utility.AppID) { return $false }
    if ($folder) {
        [void][Windows.MessageBox]::Show($owner,
            "Set the save location in Canon Scan Utility to this linked folder:`n$folder",
            'Scan to cloud folder')
    }
    $start = [Diagnostics.ProcessStartInfo]@{ FileName = 'shell:AppsFolder\' + $utility.AppID; UseShellExecute = $true }
    $process = [Diagnostics.Process]::Start($start)
    if ($process) { $process.Dispose() }
    return $true
}
function Get-WiaScan([bool]$advanced) {
    $wia = New-Object -ComObject WIA.CommonDialog
    try {
        try {
            $image = $wia.ShowAcquireImage(1,0,0,'{B96B3CAF-0728-11D3-9D7B-0000F81EF32E}',$false,$advanced,$false)
            if (!$image) { return }
            @{ Bytes = [byte[]]$image.FileData.BinaryData; Extension = $image.FileExtension }
        } catch {
            if ($_.Exception.GetBaseException().HResult -ne -2145320939) { throw }
            @{ NoDevice = $true }
        }
    } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($wia) }
}
function Show-MultiPageScan([Windows.Window]$owner,[string]$path,$scanner,[bool]$advanced,[byte[]]$firstPage) {
    $dialog = [Windows.Markup.XamlReader]::Parse(@"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        Title="Scan multiple pages" Width="820" Height="650" MinWidth="620" MinHeight="470"
        WindowStartupLocation="CenterOwner" Background="#F8F9FB"
        Foreground="#233743" FontFamily="Segoe UI">
    <Grid Margin="22">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <StackPanel Margin="0,0,0,14">
            <TextBlock Text="Scan multiple pages" FontSize="23" FontWeight="SemiBold"/>
            <TextBlock Text="Place one sheet on the scanner glass at a time. Select a page to preview it and adjust the PDF order."
                       TextWrapping="Wrap" Margin="0,6,0,0"/>
        </StackPanel>
        <Grid Grid.Row="1">
            <Grid.ColumnDefinitions><ColumnDefinition Width="172"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
            <DockPanel Margin="0,0,14,0">
                <TextBlock DockPanel.Dock="Top" Text="Pages in PDF order" FontWeight="SemiBold" Margin="0,0,0,8"/>
                <StackPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
                    <Button Name="MoveUp" Content="Move _up" Padding="6,4" Margin="0,0,0,5"/>
                    <Button Name="MoveDown" Content="Move _down" Padding="6,4" Margin="0,0,0,5"/>
                    <Button Name="RemovePage" Content="D_elete selected page" Padding="6,4"/>
                </StackPanel>
                <ListBox Name="PageList" AutomationProperties.Name="Pages in PDF order"
                         ScrollViewer.HorizontalScrollBarVisibility="Disabled"/>
            </DockPanel>
            <Border Grid.Column="1" BorderBrush="#CBD6DD" BorderThickness="1" CornerRadius="8"
                    Background="#E8EDF1" Padding="12">
                <Grid>
                    <TextBlock Name="PreviewMessage" Text="Scan a page to see its preview here."
                               HorizontalAlignment="Center" VerticalAlignment="Center"
                               TextWrapping="Wrap" TextAlignment="Center" Foreground="#435966"/>
                    <Image Name="PagePreview" Stretch="Uniform" AutomationProperties.Name="Selected page preview"/>
                </Grid>
            </Border>
        </Grid>
        <DockPanel Grid.Row="2" Margin="0,14,0,0" LastChildFill="False">
            <TextBlock Name="Status" DockPanel.Dock="Left" VerticalAlignment="Center"/>
            <WrapPanel DockPanel.Dock="Right">
                <Button Name="ScanPage" Content="_Scan next page" Padding="10,5" Margin="0,0,8,0"/>
                <Button Name="Finish" Content="Save _PDF" Padding="10,5" Margin="0,0,8,0"/>
                <Button Content="Cancel" IsCancel="True" Padding="10,5"/>
            </WrapPanel>
        </DockPanel>
    </Grid>
</Window>
"@)
    $dialog.Owner = $owner
    $list = $dialog.FindName('PageList')
    $status = $dialog.FindName('Status')
    $scanButton = $dialog.FindName('ScanPage')
    $removeButton = $dialog.FindName('RemovePage')
    $upButton = $dialog.FindName('MoveUp')
    $downButton = $dialog.FindName('MoveDown')
    $previewImage = $dialog.FindName('PagePreview')
    $previewMessage = $dialog.FindName('PreviewMessage')
    $saveButton = $dialog.FindName('Finish')
    $pages = [Collections.Generic.List[string]]::new()
    $working = Join-Path ([IO.Path]::GetTempPath()) ('OpenPhotoPrint-scan-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($working)
    function Update-ScanPreview {
        $index = $list.SelectedIndex
        $selected = $index -ge 0 -and $index -lt $pages.Count
        $upButton.IsEnabled = $selected -and $index -gt 0
        $downButton.IsEnabled = $selected -and $index -lt $pages.Count - 1
        $removeButton.IsEnabled = $selected
        $previewImage.Source = $null
        $previewMessage.Visibility = 'Visible'
        $previewMessage.Text = 'Scan a page to see its preview here.'
        if (!$selected) { return }
        try {
            $stream = [IO.File]::OpenRead($pages[$index])
            try {
                $preview = [Windows.Media.Imaging.BitmapImage]::new()
                $preview.BeginInit()
                $preview.CacheOption = 'OnLoad'
                $preview.DecodePixelWidth = 1000
                $preview.StreamSource = $stream
                $preview.EndInit()
                $preview.Freeze()
                $previewImage.Source = $preview
                $previewMessage.Visibility = 'Collapsed'
            } finally { $stream.Dispose() }
        } catch {
            $previewMessage.Text = 'This page preview could not be loaded.'
            Write-Verbose $_.Exception.Message
        }
    }
    function Update-ScanProgress([int]$selection) {
        $list.Items.Clear()
        for ($i = 0; $i -lt $pages.Count; $i++) { [void]$list.Items.Add("Page $($i + 1)") }
        $list.SelectedIndex = [Math]::Min($selection,$pages.Count - 1)
        if ($list.SelectedIndex -ge 0) { $list.ScrollIntoView($list.SelectedItem) }
        $status.Text = if ($pages.Count -eq 1) { '1 page scanned' } else { "$($pages.Count) pages scanned" }
        $scanButton.Content = if ($pages.Count) { '_Scan next page' } else { '_Scan first page' }
        $saveButton.IsEnabled = $pages.Count -gt 0
    }
    function Move-ScannedPage([int]$step) {
        $index = $list.SelectedIndex
        $target = $index + $step
        if ($index -lt 0 -or $target -lt 0 -or $target -ge $pages.Count) { return }
        $pagePath = $pages[$index]
        $pages.RemoveAt($index)
        $pages.Insert($target,$pagePath)
        Update-ScanProgress $target
    }
    $list.add_SelectionChanged({ Update-ScanPreview })
    $upButton.add_Click({ Move-ScannedPage -1 })
    $downButton.add_Click({ Move-ScannedPage 1 })
    function Add-ScannedPage([byte[]]$bytes) {
        $pagePath = Join-Path $working ('page-' + [guid]::NewGuid().ToString('N') + '.img')
        try { [IO.File]::WriteAllBytes($pagePath,$bytes) }
        catch { if ([IO.File]::Exists($pagePath)) { [IO.File]::Delete($pagePath) }; throw }
        $pages.Add($pagePath)
        Update-ScanProgress ($pages.Count - 1)
    }
    try {
        if ($firstPage) { Add-ScannedPage $firstPage }
        else { Update-ScanProgress -1 }
        Update-ScanPreview
        $scanButton.add_Click({
            $dialog.Cursor = [Windows.Input.Cursors]::Wait
            try {
                if ($scanner) { Add-ScannedPage (Get-NetworkScan $scanner) }
                else {
                    $page = Get-WiaScan $advanced
                    if ($page.NoDevice) { throw 'Windows can no longer see the scanner. Reconnect it and try this page again.' }
                    if ($page.Bytes) { Add-ScannedPage $page.Bytes }
                }
            } catch { [void][Windows.MessageBox]::Show($dialog,$_.Exception.Message,'Scan page') }
            finally { $dialog.Cursor = $null }
        })
        $removeButton.add_Click({
            $index = $list.SelectedIndex
            if ($index -lt 0) { return }
            try {
                [IO.File]::Delete($pages[$index])
                $pages.RemoveAt($index)
                Update-ScanProgress $index
            } catch { [void][Windows.MessageBox]::Show($dialog,$_.Exception.Message,'Remove page') }
        })
        $saveButton.add_Click({
            $dialog.Cursor = [Windows.Input.Cursors]::Wait
            try {
                if (!('PhotoPdf' -as [type])) {
                    Add-Type -Path (Join-Path $root 'PhotoPdf.cs') -ReferencedAssemblies System.Drawing,System.Core
                }
                $dpi = if ($scanner) { 300 } else { 0 }
                [PhotoPdf]::SaveScans($path,$pages.ToArray(),$dpi)
                $dialog.DialogResult = $true
            } catch { [void][Windows.MessageBox]::Show($dialog,$_.Exception.Message,'Save PDF') }
            finally { $dialog.Cursor = $null }
        })
        $dialog.add_Closing({
            param($sender,$eventArgs)
            if ($pages.Count -and $dialog.DialogResult -ne $true) {
                $answer = [Windows.MessageBox]::Show($dialog,'Discard the scanned pages and close?','Scan multiple pages','YesNo','Question')
                if ($answer -ne 'Yes') { $eventArgs.Cancel = $true }
            }
        })
        [void]$dialog.ShowDialog()
    } finally {
        foreach ($pagePath in $pages) { [IO.File]::Delete($pagePath) }
        [IO.Directory]::Delete($working)
    }
}
function Show-Scan([bool]$advanced,[string]$folder,[Windows.Window]$owner=$win) {
    $wiaPage = Get-WiaScan $advanced
    if (!$wiaPage) { return }
    if (!$wiaPage.NoDevice) {
        $destination = Get-ScanDestination $owner $folder $wiaPage.Extension
        if ($destination.Multiple) { Show-MultiPageScan $owner $destination.Path $null $advanced $wiaPage.Bytes }
        elseif ($destination) { Save-ScanBytes $destination.Path $wiaPage.Bytes }
        return
    }
    if ($advanced -and (Open-CanonScanUtility $owner $folder)) { return }
    $scanner = Get-NetworkScanner
    if ($scanner) {
        $destination = Get-ScanDestination $owner $folder 'jpg'
        if (!$destination) { return }
        if ($destination.Multiple) { Show-MultiPageScan $owner $destination.Path $scanner $false; return }
        $owner.Cursor = [Windows.Input.Cursors]::Wait
        try {
            $nativePdf = [IO.Path]::GetExtension($destination.Path) -eq '.pdf' -and $scanner.NativePdf
            $bytes = Get-NetworkScan $scanner $nativePdf
            Save-ScanBytes $destination.Path $bytes $nativePdf 300
        } finally { $owner.Cursor = $null }
        return
    }
    if (!$advanced -and (Open-CanonScanUtility $owner $folder)) { return }
    throw 'Windows found no scanner. Turn the scanner on, then select its network printer queue or install its scanner driver.'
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
                switch ($sender.Name) { Photo { Show-Photo $dir }; Document { Show-Document $dir $dialog }; Scan { Show-Scan $false $dir $dialog } }
            } catch { [void][Windows.MessageBox]::Show($_.Exception.Message) }
        })
    }
    [void]$dialog.ShowDialog()
}
$colors = '#7546A8','#D96934','#15826E','#286F97','#576FB9','#476B72'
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
                'Maintenance' { Show-Maintenance }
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
    (UI Ink).Text = if ($levels) { $levels -join [Environment]::NewLine } elseif ($q.DetectedErrorState -eq 5) { 'Low ink or toner' } elseif ($q.DetectedErrorState -eq 6) { 'Ink or toner empty' } elseif ( -eq 'Offline') { 'Printer offline' } elseif ( -match '^Canon TS7700 series$' -and (UI Printer).Items.Contains('Canon TS7700 series (Copy 1)')) { 'Try Canon TS7700 series (Copy 1) for ink levels.' } else { 'Levels unavailable' }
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
    if ((UI Tiles).Children.Count -ne 6 -or !(New-View 'Cloud.xaml').FindName('Provider')) { throw 'Dashboard controls missing' }
    $dashboardTiles = (UI Tiles).Children
    if ((UI Tiles).Columns -ne 3 -or $dashboardTiles[4].Tag -ne 'Cloud' -or $dashboardTiles[5].Tag -ne 'Maintenance') {
        throw 'Maintenance must appear immediately to the right of Cloud.'
    }
    $inkExample = @{ 'marker-names' = @('Color','Black'); 'marker-levels' = @(-2,80) }
    if ((Convert-IppInk $inkExample) -ne 'Black   80%' -or (Convert-IppInk @{})) {
        throw 'IPP ink display failed'
    }
    Show-Cloud -TestLinks
    $documentView = New-View 'Document.xaml'
    foreach ($controlName in 'DocumentPrinter','Preferences','OpenDocument') {
        if (!$documentView.FindName($controlName)) { throw "Missing document control: $controlName" }
    }
    $launch = New-PrinterPreferencesLaunch '\\PrintServer\Office Printer'
    if ($launch.Arguments -cne 'printui.dll,PrintUIEntry /e /n "\\PrintServer\Office Printer"' -or
        [IO.Path]::GetFileName($launch.FileName) -ne 'rundll32.exe') {
        throw 'Printer preferences launch arguments are incorrect.'
    }
    Write-Output 'Dashboard, cloud view, printer status and ink checks passed.'
    return
}
$win.add_ContentRendered({ Refresh-Printers })
[void]$win.ShowDialog()
