param([switch]$SelfTest, [string]$PrinterName, [string]$InitialDirectory)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms,System.Drawing

function Get-FitRectangle($bounds, $width, $height) {
    $scale = [Math]::Min($bounds.Width / $width, $bounds.Height / $height)
    $w = $width * $scale
    $h = $height * $scale
    [Drawing.RectangleF]::new($bounds.X + ($bounds.Width-$w)/2, $bounds.Y + ($bounds.Height-$h)/2, $w, $h)
}
if ($SelfTest) {
    $r = Get-FitRectangle ([Drawing.Rectangle]::new(10,20,200,300)) 400 200
    if ($r.X -ne 10 -or $r.Y -ne 120 -or $r.Width -ne 200 -or $r.Height -ne 100) { throw 'Landscape fit failed' }
    $r = Get-FitRectangle ([Drawing.Rectangle]::new(0,0,300,200)) 100 200
    if ($r.X -ne 100 -or $r.Height -ne 200) { throw 'Portrait fit failed' }
    Write-Output 'Photo layout checks passed.'
    return
}

[Windows.Forms.Application]::EnableVisualStyles()
$form = [Windows.Forms.Form]::new()
$form.Text = 'Open Photo Print'
$form.Size = [Drawing.Size]::new(840,650)
$form.MinimumSize = [Drawing.Size]::new(620,400)
$picture = [Windows.Forms.PictureBox]::new()
$picture.Dock = 'Fill'
$picture.SizeMode = 'Zoom'
$picture.BackColor = [Drawing.Color]::FromArgb(36,39,42)
$bar = [Windows.Forms.FlowLayoutPanel]::new()
$bar.Dock = 'Top'
$bar.AutoSize = $true
$bar.Padding = [Windows.Forms.Padding]::new(8)
function Add-Button($caption) {
    $button = [Windows.Forms.Button]::new()
    $button.Text = $caption
    $button.AutoSize = $true
    $bar.Controls.Add($button)
    $button
}
$open = Add-Button 'Open photo...'
$setup = Add-Button 'Page setup...'
$preview = Add-Button 'Print preview'
$print = Add-Button 'Print...'
$form.Controls.Add($picture)
$form.Controls.Add($bar)
$doc = [Drawing.Printing.PrintDocument]::new()
if ($PrinterName) { $doc.PrinterSettings.PrinterName = $PrinterName }
$doc.OriginAtMargins = $true
$doc.DefaultPageSettings.Margins = [Drawing.Printing.Margins]::new(50,50,50,50)
$doc.add_PrintPage({
    param($sender,$page)
    $area = [Drawing.Rectangle]::new(0,0,$page.MarginBounds.Width,$page.MarginBounds.Height)
    if ($area.Width -le 0 -or $area.Height -le 0) { throw 'Reduce the margins in Page setup.' }
    $rect = Get-FitRectangle $area $picture.Image.Width $picture.Image.Height
    $page.Graphics.InterpolationMode = 'HighQualityBicubic'
    $page.Graphics.DrawImage($picture.Image,$rect)
})
function Show-PrintDialog($dialog) {
    try {
        $dialog.Document = $doc
        if ($dialog.ShowDialog($form) -eq 'OK' -and $dialog -is [Windows.Forms.PrintDialog]) { $doc.Print() }
    } catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message,'Printer message') }
    finally { $dialog.Dispose() }
}
$preview.Enabled = $print.Enabled = $false
$setup.add_Click({ Show-PrintDialog ([Windows.Forms.PageSetupDialog]::new()) })
$preview.add_Click({ Show-PrintDialog ([Windows.Forms.PrintPreviewDialog]::new()) })
$print.add_Click({ Show-PrintDialog ([Windows.Forms.PrintDialog]::new()) })
$open.add_Click({
    $picker = [Windows.Forms.OpenFileDialog]::new()
    if ($InitialDirectory) { $picker.InitialDirectory = $InitialDirectory }
    $picker.Filter = 'Photos|*.jpg;*.jpeg;*.png;*.bmp'
    try {
        if ($picker.ShowDialog($form) -ne 'OK') { return }
        $source = [Drawing.Image]::FromFile($picker.FileName)
        try {
            if ($source.PropertyIdList -contains 274) {
                $orientation = [BitConverter]::ToUInt16($source.GetPropertyItem(274).Value,0)
                $rotation = @(0,0,4,2,6,5,1,7,3)
                if ($orientation -in (2..8)) { $source.RotateFlip($rotation[$orientation]) }
            }
            $photo = [Drawing.Bitmap]::new($source)
        } finally { $source.Dispose() }
        $old = $picture.Image
        $picture.Image = $photo
        if ($old) { $old.Dispose() }
        $doc.DocumentName = [IO.Path]::GetFileName($picker.FileName)
        $form.Text = "$($doc.DocumentName) - Open Photo Print"
        $preview.Enabled = $print.Enabled = $true
    } catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message,'Cannot open photo') }
    finally { $picker.Dispose() }
})
try { [void]$form.ShowDialog() }
finally {
    if ($picture.Image) { $picture.Image.Dispose() }
    $doc.Dispose()
    $form.Dispose()
}

