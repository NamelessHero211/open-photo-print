param([switch]$SelfTest, [string]$PrinterName, [string]$InitialDirectory)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
if (!('PhotoTone' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'PhotoTone.cs') -ReferencedAssemblies System.Drawing
}

if (!('PhotoPdf' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'PhotoPdf.cs') -ReferencedAssemblies System.Drawing,System.Core
}
function Get-FitRectangle($bounds, $width, $height) {
    $scale = [Math]::Min($bounds.Width / $width, $bounds.Height / $height)
    $w = $width * $scale
    $h = $height * $scale
    [Drawing.RectangleF]::new($bounds.X + ($bounds.Width-$w)/2, $bounds.Y + ($bounds.Height-$h)/2, $w, $h)
}
function Get-PhotoCrop($width,$height,[double]$ratio,[int]$horizontal,[int]$vertical) {
    $cropWidth = $width
    $cropHeight = $height
    if ($ratio -gt 0) {
        $cropWidth = [Math]::Max(1,[int][Math]::Floor([Math]::Min($width,$height * $ratio)))
        $cropHeight = [Math]::Max(1,[int][Math]::Floor([Math]::Min($height,$width / $ratio)))
    }
    [Drawing.Rectangle]::new(
        [int](($width-$cropWidth) * $horizontal / 100.0),
        [int](($height-$cropHeight) * $vertical / 100.0),
        $cropWidth,$cropHeight)
}

function New-PhotoColorMatrix([int]$light,[int]$contrast,[int]$saturation,[int]$warmth,[string]$filter) {
    switch ($filter) {
        'Black and white' { $saturation = -100 }
        'Sepia' { $saturation = -100; $warmth += 35 }
        'Vivid' { $saturation += 25; $contrast += 12 }
        'Soft' { $contrast -= 18; $light += 5 }
    }
    $chroma = [Math]::Max(0,1 + $saturation / 100.0)
    $gain = [Math]::Max(0,1 + $contrast / 100.0)
    $weights = @(0.2126,0.7152,0.0722)
    $matrix = [Drawing.Imaging.ColorMatrix]::new()
    for ($channel = 0; $channel -lt 3; $channel++) {
        for ($output = 0; $output -lt 3; $output++) {
            $coefficient = (1 - $chroma) * $weights[$channel]
            if ($channel -eq $output) { $coefficient += $chroma }
            $matrix.set_Item($channel,$output,[single]($coefficient * $gain))
        }
    }
    $offset = (1 - $gain) / 2 + $light / 200.0
    $matrix.Matrix40 = $offset + $warmth / 300.0
    $matrix.Matrix41 = $offset
    $matrix.Matrix42 = $offset - $warmth / 300.0
    $matrix
}

if ($SelfTest) {
    $r = Get-FitRectangle ([Drawing.Rectangle]::new(10,20,200,300)) 400 200
    if ($r.X -ne 10 -or $r.Y -ne 120 -or $r.Width -ne 200 -or $r.Height -ne 100) { throw 'Landscape fit failed' }
    $r = Get-FitRectangle ([Drawing.Rectangle]::new(0,0,300,200)) 100 200
    if ($r.X -ne 100 -or $r.Height -ne 200) { throw 'Portrait fit failed' }
    $crop = Get-PhotoCrop 400 200 1 100 50
    if ($crop.X -ne 200 -or $crop.Width -ne 200 -or $crop.Height -ne 200) { throw 'Crop alignment failed' }
    $natural = Get-PhotoCrop 200 400 0 10 10
    if ($natural.Width -ne 200 -or $natural.Height -ne 400) { throw 'Original aspect ratio failed' }
    $neutral = New-PhotoColorMatrix 0 0 0 0 'Original'
    $gray = New-PhotoColorMatrix 0 0 0 0 'Black and white'
    if ($neutral.Matrix00 -ne 1 -or $neutral.Matrix40 -ne 0 -or $gray.Matrix00 -ne $gray.Matrix01) { throw 'Photo color matrix failed' }
}

[Windows.Forms.Application]::EnableVisualStyles()
$form = [Windows.Forms.Form]::new()
$form.Text = 'Open Photo Print'
$form.Size = [Drawing.Size]::new(1020,730)
$form.MinimumSize = [Drawing.Size]::new(730,500)
$picture = [Windows.Forms.PictureBox]::new()
$picture.Dock = 'Fill'
$images = @{ Original = $null; Working = $null; Version = 0; Preview = $null; PreviewKey = $null }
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
$saveCopy = Add-Button 'Save a copy...'
$savePdf = Add-Button 'Save as PDF...'
$reset = Add-Button 'Reset edits'
$reset.Enabled = $false
$toolsPane = [Windows.Forms.Panel]::new()
$toolsPane.Dock = 'Left'
$toolsPane.Width = 390

$rail = [Windows.Forms.FlowLayoutPanel]::new()
$rail.Dock = 'Left'
$rail.Width = 78
$rail.FlowDirection = 'TopDown'
$rail.WrapContents = $false
$rail.Padding = [Windows.Forms.Padding]::new(4,8,4,0)
$rail.BackColor = [Drawing.Color]::FromArgb(227,235,241)

$panelHost = [Windows.Forms.Panel]::new()
$panelHost.Dock = 'Fill'
$categories = [ordered]@{}
$categoryButtons = @{}
$symbols = @{ Effects = 'ƒx'; Crop = '⌗'; 'Mark Up' = '✎'; 'Media Type' = '▤' }
foreach ($category in 'Effects','Crop','Mark Up','Media Type') {
    $panel = [Windows.Forms.FlowLayoutPanel]::new()
    $panel.Dock = 'Fill'
    $panel.FlowDirection = 'TopDown'
    $panel.WrapContents = $false
    $panel.AutoScroll = $true
    $panel.Padding = [Windows.Forms.Padding]::new(12)
    $panel.BackColor = [Drawing.Color]::FromArgb(243,246,248)
    $panel.Enabled = $false
    $panel.Visible = $false
    $categories[$category] = $panel
    $panelHost.Controls.Add($panel)

    $tab = [Windows.Forms.RadioButton]::new()
    $tab.Appearance = 'Button'
    $tab.TextAlign = 'MiddleCenter'
    $tab.Text = $symbols[$category] + [Environment]::NewLine + $category
    $tab.AccessibleName = $category
    $tab.Tag = $category
    $tab.Width = 64
    $tab.Height = 58
    $tab.UseVisualStyleBackColor = $true
    $tab.add_CheckedChanged({
        param($sender,$eventArgs)
        if ($sender.Checked) {
            Show-EditorCategory $sender.Tag
            if ($sender.Tag -eq 'Media Type' -and !$SelfTest) { Update-PhotoMedia }
        }
    })
    $categoryButtons[$category] = $tab
    $rail.Controls.Add($tab)
}
function Show-EditorCategory([string]$category) {
    foreach ($name in $categories.Keys) {
        $categories[$name].Visible = $name -eq $category
    }
    $categories[$category].BringToFront()
}
$toolsPane.Controls.Add($panelHost)
$toolsPane.Controls.Add($rail)
$editor = $categories['Effects']
$cropPresets = [ordered]@{
    'Freeform' = 0
    'Original' = 0
    'Square' = 1
    '3:2' = 3/2
    '4:3' = 4/3
    '5:3' = 5/3
    '7:5' = 7/5
    '10:8' = 10/8
    '16:9' = 16/9
    '2:3' = 2/3
    '3:4' = 3/4
    '3:5' = 3/5
    '5:7' = 5/7
    '8:10' = 8/10
    '9:16' = 9/16
    '3:1' = 3
    '1:2' = .5
    'Profile picture' = 1
    'Instagram story' = 9/16
    'Instagram post' = 1
    'WhatsApp story' = 9/16
    'X cover' = 3
    'Snapchat' = 9/16
    'YouTube' = 16/9
    'Facebook post' = 1.91
    'Facebook story' = 9/16
    'LinkedIn cover' = 4
}
function Add-EditLabel([string]$text) {
    $label = [Windows.Forms.Label]::new()
    $label.Text = $text
    $label.Width = 178
    $label.Margin = [Windows.Forms.Padding]::new(3,5,3,0)
    [void]$editor.Controls.Add($label)
}
function Add-EditChoice([string]$text,$choices) {
    Add-EditLabel $text
    $choice = [Windows.Forms.ComboBox]::new()
    $choice.AccessibleName = $text
    $choice.Width = 174
    $choice.DropDownStyle = 'DropDownList'
    foreach ($item in $choices) { [void]$choice.Items.Add($item) }
    $choice.SelectedIndex = 0
    $choice.add_SelectedIndexChanged({ $picture.Invalidate() })
    [void]$editor.Controls.Add($choice)
    $choice
}
function Add-EditSection([string]$text) {
    $heading = [Windows.Forms.Label]::new()
    $heading.Text = $text
    $heading.AutoSize = $true
    $heading.Font = [Drawing.Font]::new($heading.Font,[Drawing.FontStyle]::Bold)
    $heading.Margin = [Windows.Forms.Padding]::new(3,12,3,3)
    [void]$editor.Controls.Add($heading)
}
function Add-EditSlider([string]$text,[int]$min,[int]$max,[int]$initial,[string[]]$trackColors) {
    Add-EditLabel $text
    $row = [Windows.Forms.Panel]::new()
    $row.Width = 242
    $row.Height = if ($trackColors) { 40 } else { 34 }
    $slider = [Windows.Forms.TrackBar]::new()
    $slider.AccessibleName = $text + ' slider'
    $slider.TickStyle = 'None'
    $slider.Minimum = $min
    $slider.Maximum = $max
    $slider.Value = $initial
    $slider.Width = 172
    $slider.AutoSize = $false
    $slider.Height = 28
    $number = [Windows.Forms.NumericUpDown]::new()
    $number.AccessibleName = $text + ' value'
    $number.Location = [Drawing.Point]::new(177,4)
    $number.Width = 60
    $number.Minimum = $min
    $number.Maximum = $max
    $number.Value = $initial
    $slider.Tag = $number
    $number.Tag = $slider
    $slider.add_ValueChanged({ param($sender,$eventArgs) $sender.Tag.Value = $sender.Value })
    $number.add_ValueChanged({
        param($sender,$eventArgs)
        $sender.Tag.Value = [int]$sender.Value
        $picture.Invalidate()
    })
    $row.Controls.Add($slider)
    $row.Controls.Add($number)
    if ($trackColors) {
        $strip = [Windows.Forms.Panel]::new()
        $strip.Location = [Drawing.Point]::new(8,29)
        $strip.Size = [Drawing.Size]::new(156,3)
        $strip.Tag = $trackColors
        $strip.add_Paint({
            param($sender,$eventArgs)
            $colorList = [Drawing.Color[]]@($sender.Tag | ForEach-Object { [Drawing.ColorTranslator]::FromHtml($_) })
            $stops = [single[]]@(for ($i = 0; $i -lt $colorList.Count; $i++) { $i / ($colorList.Count - 1.0) })
            $brush = [Drawing.Drawing2D.LinearGradientBrush]::new($sender.ClientRectangle,$colorList[0],$colorList[-1],[single]0)
            try {
                $blend = [Drawing.Drawing2D.ColorBlend]::new($colorList.Count)
                $blend.Colors = $colorList
                $blend.Positions = $stops
                $brush.InterpolationColors = $blend
                $eventArgs.Graphics.FillRectangle($brush,$sender.ClientRectangle)
            } finally { $brush.Dispose() }
        })
        $row.Controls.Add($strip)
    }
    [void]$editor.Controls.Add($row)
    $number
}
$adjustments = [ordered]@{}
$hueTrack = '#E3393B','#EDB62E','#36B971','#29B6DB','#6756CE','#E3393B'
$intensityTrack = '#D8DFE5','#61BFB5','#F08D32'
Add-EditSection 'Light'
foreach ($name in 'Exposure','Contrast','Highlights','Shadows','Whites','Blacks') {
    $adjustments[$name] = Add-EditSlider $name -100 100 0
}
Add-EditSection 'Color'
$adjustments['Temperature'] = Add-EditSlider 'Temperature' -100 100 0 @('#5265C7','#E9B92F')
$adjustments['Tint'] = Add-EditSlider 'Tint' -100 100 0 @('#25A87B','#9B53B1')
$adjustments['Vibrance'] = Add-EditSlider 'Vibrance' -100 100 0 $intensityTrack
$adjustments['Saturation'] = Add-EditSlider 'Saturation' -100 100 0 $intensityTrack

Add-EditSection 'Effects'
$adjustments['Clarity'] = Add-EditSlider 'Clarity' -100 100 0
$adjustments['Grain'] = Add-EditSlider 'Grain' 0 100 0
$adjustments['Dehaze'] = Add-EditSlider 'Dehaze' -100 100 0
$adjustments['Fade'] = Add-EditSlider 'Fade' 0 100 0
$filter = Add-EditChoice 'Filter' @('Original','Black and white','Sepia','Vivid','Soft')

Add-EditSection 'Details'
$adjustments['Sharpen'] = Add-EditSlider 'Sharpen' 0 100 0
$adjustments['LuminanceNoise'] = Add-EditSlider 'Reduce luminance noise' 0 100 0
$adjustments['ColorNoise'] = Add-EditSlider 'Reduce color noise' 0 100 0

Add-EditSection 'Split Tone'
$adjustments['HighlightHue'] = Add-EditSlider 'Highlight hue (°)' 0 360 0 $hueTrack
$adjustments['HighlightSaturation'] = Add-EditSlider 'Highlight saturation' 0 100 0
$adjustments['ShadowHue'] = Add-EditSlider 'Shadow hue (°)' 0 360 0 $hueTrack
$adjustments['ShadowSaturation'] = Add-EditSlider 'Shadow saturation' 0 100 0
$adjustments['Balance'] = Add-EditSlider 'Balance' -100 100 0

Add-EditSection 'Blur'
$adjustments['RadialBlur'] = Add-EditSlider 'Radial' 0 100 0
$adjustments['FullBlur'] = Add-EditSlider 'Full' 0 100 0

Add-EditSection 'Vignette'
$adjustments['VignetteAmount'] = Add-EditSlider 'Amount' -100 100 0
$adjustments['VignetteMidpoint'] = Add-EditSlider 'Midpoint' 0 100 50
$editor = $categories['Crop']
Add-EditSection 'Crop'
$straighten = Add-EditSlider 'Straighten (°)' -45 45 0
$transformBar = [Windows.Forms.FlowLayoutPanel]::new()
$transformBar.Size = [Drawing.Size]::new(276,43)
$transformBar.WrapContents = $false
$transforms = [ordered]@{
    'Rotate left' = @(3,'↶')
    'Rotate right' = @(1,'↷')
    'Flip horizontal' = @(4,'↔')
    'Flip vertical' = @(6,'↕')
}
$transformTips = [Windows.Forms.ToolTip]::new()
foreach ($label in $transforms.Keys) {
    $button = [Windows.Forms.Button]::new()
    $button.Text = $transforms[$label][1]
    $button.AccessibleName = $label
    $button.Tag = $transforms[$label][0]
    $button.Size = [Drawing.Size]::new(44,34)
    $button.Font = [Drawing.Font]::new('Segoe UI',14)
    $transformTips.SetToolTip($button,$label)
    $button.add_Click({
        param($sender,$eventArgs)
        $images.Working.RotateFlip([Drawing.RotateFlipType]$sender.Tag)
        $images.Version++
        $picture.Invalidate()
    })
    $transformBar.Controls.Add($button)
}
$editor.Controls.Add($transformBar)

$cropOptions = [Windows.Forms.FlowLayoutPanel]::new()
$cropOptions.AutoSize = $true
$cropOptions.FlowDirection = 'TopDown'
$cropOptions.WrapContents = $false
$editor = $cropOptions
Add-EditSection 'Crop position and size'
$cropWidth = Add-EditSlider 'Freeform width (%)' 5 100 100
$cropHeight = Add-EditSlider 'Freeform height (%)' 5 100 100
$cropX = Add-EditSlider 'Crop left/right' 0 100 50
$cropY = Add-EditSlider 'Crop up/down' 0 100 50

$editor = $categories['Crop']
Add-EditSection 'Suggested'
$presetGrid = [Windows.Forms.FlowLayoutPanel]::new()
$presetGrid.Width = 276
$presetGrid.Height = 84 * [int][Math]::Ceiling($cropPresets.Count / 3.0)
$presetGrid.FlowDirection = 'LeftToRight'
$presetGrid.WrapContents = $true
$presetButtons = @{}
$cropSelection = @{ Name = 'Original' }
foreach ($label in $cropPresets.Keys) {
    $tile = [Windows.Forms.RadioButton]::new()
    $tile.Appearance = 'Button'
    $tile.FlatStyle = 'Flat'
    $tile.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(213,223,231)
    $tile.FlatAppearance.CheckedBackColor = [Drawing.Color]::FromArgb(217,235,248)
    $tile.BackColor = [Drawing.Color]::FromArgb(250,252,253)
    $tile.Size = [Drawing.Size]::new(84,78)
    $tile.Margin = [Windows.Forms.Padding]::new(3)
    $tile.Padding = [Windows.Forms.Padding]::new(0,4,0,0)
    $tile.Text = $label
    $tile.AccessibleName = $label
    $tile.TextAlign = 'BottomCenter'
    $tile.ImageAlign = 'TopCenter'
    $tile.Tag = $label
    $thumbRatio = if ($cropPresets[$label] -gt 0) { $cropPresets[$label] } else { 4/3 }
    $thumb = [Drawing.Bitmap]::new(62,42)
    $surface = [Drawing.Graphics]::FromImage($thumb)
    try {
        $icon = Get-FitRectangle ([Drawing.Rectangle]::new(3,3,56,36)) $thumbRatio 1
        $surface.FillRectangle([Drawing.Brushes]::LightSteelBlue,$icon)
        $surface.DrawRectangle([Drawing.Pens]::SlateGray,$icon.X,$icon.Y,$icon.Width,$icon.Height)
    } finally { $surface.Dispose() }
    $tile.Image = $thumb
    $tile.add_CheckedChanged({
        param($sender,$eventArgs)
        if (!$sender.Checked) { return }
        $cropSelection.Name = [string]$sender.Tag
        $freeform = $cropSelection.Name -eq 'Freeform'
        $cropWidth.Parent.Enabled = $cropHeight.Parent.Enabled = $freeform
        $picture.Invalidate()
    })
    $presetButtons[$label] = $tile
    $presetGrid.Controls.Add($tile)
}
$editor.Controls.Add($presetGrid)
$editor.Controls.Add($cropOptions)
$presetButtons['Original'].Checked = $true

Add-EditSection 'Print size'
$printScale = Add-EditSlider 'Print scale (%)' 25 100 100

function Get-CurrentPhotoCrop($image) {
    $width = $image.Width
    $height = $image.Height
    if ($cropSelection.Name -ne 'Freeform') {
        return Get-PhotoCrop $width $height $cropPresets[$cropSelection.Name] $cropX.Value $cropY.Value
    }
    $w = [Math]::Max(1,[int]($width * $cropWidth.Value / 100.0))
    $h = [Math]::Max(1,[int]($height * $cropHeight.Value / 100.0))
    [Drawing.Rectangle]::new(
        [int](($width - $w) * $cropX.Value / 100.0),
        [int](($height - $h) * $cropY.Value / 100.0),$w,$h)
}

$editor = $categories['Mark Up']
$markState = @{
    Tool = 'Simple'
    Items = [Collections.Generic.List[object]]::new()
    Draft = $null
    Undo = [Collections.Generic.Stack[object]]::new()
}
$markHint = [Windows.Forms.Label]::new()
$markHint.Size = [Drawing.Size]::new(254,32)
$editor.Controls.Add($markHint)
$markButtons = @{}
$groups = [ordered]@{
    Text = [ordered]@{ 'Simple' = 'Aa'; 'Vibrant' = 'Aa' }
    Shapes = [ordered]@{
        'Box outline' = '□'; 'Solid box' = '■'; 'Highlight box' = '▧'
        'Circle outline' = '○'; 'Arrow' = '↗'; 'Line' = '―'
    }
    Drawing = [ordered]@{ 'Pen' = '∿'; 'Highlighter' = '▬'; 'Eraser' = '◇' }
}
foreach ($group in $groups.Keys) {
    Add-EditSection $group
    $grid = [Windows.Forms.FlowLayoutPanel]::new()
    $grid.Size = [Drawing.Size]::new(276,72 * [int][Math]::Ceiling($groups[$group].Count / 3.0))
    foreach ($tool in $groups[$group].Keys) {
        $button = [Windows.Forms.Button]::new()
        $button.Size = [Drawing.Size]::new(84,65)
        $button.FlatStyle = 'Flat'
        $button.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(213,223,231)
        $button.BackColor = [Drawing.Color]::White
        $button.Text = $groups[$group][$tool] + [Environment]::NewLine + $tool
        $button.AccessibleName = $tool
        $button.Tag = $tool
        $button.add_Click({ param($sender,$eventArgs) Select-MarkTool $sender.Tag })
        $markButtons[$tool] = $button
        $grid.Controls.Add($button)
    }
    $editor.Controls.Add($grid)
}
Add-EditLabel 'Text to place'
$captionBox = [Windows.Forms.TextBox]::new()
$captionBox.AccessibleName = 'Text to place'
$captionBox.Width = 242
$captionBox.MaxLength = 160
$editor.Controls.Add($captionBox)
$markColor = Add-EditChoice 'Color' @('Tool default','White','Black','Yellow','OrangeRed','DodgerBlue','LawnGreen')
$strokeSize = Add-EditSlider 'Stroke size (%)' 1 12 2
$textSize = Add-EditSlider 'Text size (%)' 2 15 6
$undoMark = [Windows.Forms.Button]::new()
$undoMark.Text = 'Undo mark'
$undoMark.Size = [Drawing.Size]::new(118,30)
$undoMark.Enabled = $false
$editor.Controls.Add($undoMark)
function Undo-PhotoMark {
    if (!$markState.Undo.Count) { return }
    $operation = $markState.Undo.Pop()
    if ($operation.Removed) { $markState.Items.Insert($operation.Index,$operation.Mark) }
    else { $markState.Items.RemoveAt($operation.Index) }
    $undoMark.Enabled = $markState.Undo.Count -gt 0
    $picture.Invalidate()
}
$undoMark.add_Click({ Undo-PhotoMark })
function Select-MarkTool([string]$name) {
    $markState.Tool = $name
    foreach ($tool in $markButtons.Keys) {
        $markButtons[$tool].BackColor = if ($tool -eq $name) {
            [Drawing.Color]::FromArgb(217,235,248)
        } else { [Drawing.Color]::White }
    }
    $textTool = $name -in 'Simple','Vibrant'
    $markHint.Text = if ($textTool) { 'Enter text below, then click the photo to place it.' }
                    elseif ($name -eq 'Eraser') { 'Click a mark to remove it.' }
                    else { 'Click and drag on the photo.' }
    $captionBox.Enabled = $textTool
    $textSize.Parent.Enabled = $textTool
    $strokeSize.Parent.Enabled = !$textTool -and $name -ne 'Eraser'
    $markColor.Enabled = $name -ne 'Eraser'
}
Select-MarkTool 'Simple'
$editor = $categories['Media Type']
Add-EditSection 'Media Type'
$mediaList = [Windows.Forms.ListBox]::new()
$mediaList.AccessibleName = 'Paper media type'
$mediaList.Size = [Drawing.Size]::new(267,383)
$mediaList.HorizontalScrollbar = $true
$mediaList.IntegralHeight = $false
[void]$mediaList.Items.Add('Printer default')
$mediaList.SelectedIndex = 0
$editor.Controls.Add($mediaList)
$mediaStatus = [Windows.Forms.Label]::new()
$mediaStatus.Size = [Drawing.Size]::new(262,52)
$editor.Controls.Add($mediaStatus)
$mediaState = @{ Printer = $null }
$categoryButtons['Effects'].Checked = $true

function Reset-PhotoEdits {
    $replacement = [Drawing.Bitmap]::new($images.Original)
    if ($images.Working) { $images.Working.Dispose() }
    $images.Working = $replacement
    $presetButtons['Original'].Checked = $true
    $straighten.Value = 0
    $cropWidth.Value = $cropHeight.Value = 100
    $filter.SelectedIndex = 0
    $cropX.Value = $cropY.Value = 50
    foreach ($name in $adjustments.Keys) {
        $adjustments[$name].Value = if ($name -eq 'VignetteMidpoint') { 50 } else { 0 }
    }
    $printScale.Value = 100
    $captionBox.Clear()
    $markColor.SelectedIndex = 0
    $strokeSize.Value = 2
    $textSize.Value = 6
    $markState.Items.Clear()
    $mediaList.SelectedIndex = 0
    $markState.Draft = $null
    $markState.Undo.Clear()
    $undoMark.Enabled = $false
    $images.Version++
    Select-MarkTool 'Simple'
    $picture.Invalidate()
}
$reset.add_Click({ Reset-PhotoEdits })
$form.Controls.Add($picture)
$form.Controls.Add($toolsPane)

function Get-EditedBitmap([Drawing.Rectangle]$crop,[int]$pixelWidth,[int]$pixelHeight) {
    $result = [Drawing.Bitmap]::new($pixelWidth,$pixelHeight,[Drawing.Imaging.PixelFormat]::Format32bppArgb)
    try {
        $surface = [Drawing.Graphics]::FromImage($result)
        $attributes = [Drawing.Imaging.ImageAttributes]::new()
        try {
            $surface.InterpolationMode = 'HighQualityBicubic'
            $surface.PixelOffsetMode = 'HighQuality'
            $attributes.SetWrapMode([Drawing.Drawing2D.WrapMode]::TileFlipXY)
            $target = [Drawing.Rectangle]::new(0,0,$pixelWidth,$pixelHeight)
            if ($straighten.Value -eq 0) {
                $surface.DrawImage($images.Working,$target,$crop.X,$crop.Y,$crop.Width,$crop.Height,[Drawing.GraphicsUnit]::Pixel,$attributes)
            } else {
                $angle = [double]$straighten.Value
                $radians = $angle * [Math]::PI / 180
                $sine = [Math]::Abs([Math]::Sin($radians))
                $cosine = [Math]::Abs([Math]::Cos($radians))
                # Enlarge only enough for the rotated crop to cover all four output corners.
                $zoom = $cosine + $sine * [Math]::Max($crop.Width / $crop.Height,$crop.Height / $crop.Width)
                $surface.TranslateTransform([single]($pixelWidth / 2.0),[single]($pixelHeight / 2.0))
                $surface.ScaleTransform([single]($pixelWidth / $crop.Width),[single]($pixelHeight / $crop.Height))
                $surface.RotateTransform([single]$angle)
                $surface.ScaleTransform([single]$zoom,[single]$zoom)
                $surface.TranslateTransform([single](-$crop.Width / 2.0),[single](-$crop.Height / 2.0))
                $cropBounds = [Drawing.Rectangle]::new(0,0,$crop.Width,$crop.Height)
                $surface.DrawImage($images.Working,$cropBounds,$crop.X,$crop.Y,$crop.Width,$crop.Height,[Drawing.GraphicsUnit]::Pixel,$attributes)
            }
        } finally { $attributes.Dispose(); $surface.Dispose() }

        $tone = [PhotoTone]::new()
        $hasAdjustments = $false
        foreach ($name in $adjustments.Keys) {
            $tone.$name = [int]$adjustments[$name].Value
            if ($name -ne 'VignetteMidpoint' -and $tone.$name) { $hasAdjustments = $true }
        }
        if ($hasAdjustments) { $tone.Apply($result) }
        $result
    } catch {
        $result.Dispose()
        throw
    }
}
function Get-MarkPoint($point,[Drawing.Rectangle]$rect) {
    [Drawing.PointF]::new([single]($rect.X + $point.X * $rect.Width),[single]($rect.Y + $point.Y * $rect.Height))
}
function New-MarkPath($mark,[Drawing.Rectangle]$rect) {
    $first = Get-MarkPoint $mark.Points[0] $rect
    $last = Get-MarkPoint $mark.Points[$mark.Points.Count - 1] $rect
    $width = [Math]::Abs($last.X - $first.X)
    $height = [Math]::Abs($last.Y - $first.Y)
    $box = [Drawing.RectangleF]::new([Math]::Min($first.X,$last.X),[Math]::Min($first.Y,$last.Y),$width,$height)
    $path = [Drawing.Drawing2D.GraphicsPath]::new()
    switch ($mark.Kind) {
        { $_ -in 'Box outline','Solid box','Highlight box' } {
            if ($width -gt 0 -and $height -gt 0) { $path.AddRectangle($box) }
        }
        'Circle outline' {
            if ($width -gt 0 -and $height -gt 0) { $path.AddEllipse($box) }
        }
        { $_ -in 'Line','Arrow' } {
            if ($width -gt 0 -or $height -gt 0) { $path.AddLine($first,$last) }
        }
        default {
            if ($mark.Points.Count -gt 1) {
                $points = [Drawing.PointF[]]@(foreach ($point in $mark.Points) { Get-MarkPoint $point $rect })
                $path.AddLines($points)
            }
        }
    }
    return $path
}
function Get-MarkTextBounds($mark,[Drawing.Rectangle]$rect) {
    $at = Get-MarkPoint $mark.Points[0] $rect
    [Drawing.RectangleF]::new($at.X,$at.Y,[Math]::Max(1,$rect.Right-$at.X),[Math]::Max(1,$rect.Bottom-$at.Y))
}
function Draw-PhotoMarks($graphics,[Drawing.Rectangle]$rect,[switch]$PrintPage) {
    if (!$markState.Items.Count -and !$markState.Draft) { return }
    $canvas = $graphics.Save()
    try {
        $graphics.SetClip($rect,[Drawing.Drawing2D.CombineMode]::Intersect)
        $graphics.SmoothingMode = 'AntiAlias'
        foreach ($mark in (@($markState.Items.ToArray()) + @($markState.Draft))) {
            if (!$mark) { continue }
            $size = [single][Math]::Max(1,([Math]::Min($rect.Width,$rect.Height) * $mark.Size / 100.0))
            $brush = [Drawing.SolidBrush]::new($mark.Color)
            try {
                if ($mark.Kind -in 'Simple','Vibrant') {
                    $unit = if ($PrintPage) { [Drawing.GraphicsUnit]::Point } else { [Drawing.GraphicsUnit]::Pixel }
                    $fontSize = if ($PrintPage) { $size * .72 } else { $size }
                    $style = if ($mark.Kind -eq 'Vibrant') { [Drawing.FontStyle]::Bold } else { [Drawing.FontStyle]::Regular }
                    $font = [Drawing.Font]::new('Segoe UI',[single]$fontSize,$style,$unit)
                    try { $graphics.DrawString($mark.Text,$font,$brush,(Get-MarkTextBounds $mark $rect)) }
                    finally { $font.Dispose() }
                    continue
                }

                $path = New-MarkPath $mark $rect
                $pen = [Drawing.Pen]::new($brush,$size)
                try {
                    if ($mark.Kind -in 'Solid box','Highlight box') {
                        if ($path.PointCount) { $graphics.FillPath($brush,$path) }
                    } elseif ($path.PointCount) {
                        $pen.StartCap = $pen.EndCap = 'Round'
                        $pen.LineJoin = 'Round'
                        if ($mark.Kind -eq 'Arrow') { $pen.EndCap = 'ArrowAnchor' }
                        $graphics.DrawPath($pen,$path)
                    } elseif ($mark.Kind -in 'Pen','Highlighter') {
                        $point = Get-MarkPoint $mark.Points[0] $rect
                        $graphics.FillEllipse($brush,[single]($point.X-$size/2),[single]($point.Y-$size/2),$size,$size)
                    }
                } finally { $pen.Dispose(); $path.Dispose() }
            } finally { $brush.Dispose() }
        }
    } finally { $graphics.Restore($canvas) }
}
function Get-PhotoDestination($bounds,$crop,[double]$scale = 1) {
    $fit = Get-FitRectangle $bounds $crop.Width $crop.Height
    $width = $fit.Width * $scale
    $height = $fit.Height * $scale
    [Drawing.Rectangle]::new(
        [int]($fit.X + ($fit.Width-$width)/2),[int]($fit.Y + ($fit.Height-$height)/2),
        [Math]::Max(1,[int]$width),[Math]::Max(1,[int]$height))
}
function Get-NormalizedMarkPoint([Drawing.Point]$point,[Drawing.Rectangle]$rect) {
    [Drawing.PointF]::new(
        [single][Math]::Max(0,[Math]::Min(1,($point.X-$rect.X) / $rect.Width)),
        [single][Math]::Max(0,[Math]::Min(1,($point.Y-$rect.Y) / $rect.Height)))
}
function Remove-MarkAt([Drawing.Point]$point,[Drawing.Rectangle]$rect) {
    $pointer = [Drawing.PointF]::new($point.X,$point.Y)
    for ($i = $markState.Items.Count - 1; $i -ge 0; $i--) {
        $mark = $markState.Items[$i]
        $thickness = [single]([Math]::Min($rect.Width,$rect.Height) * $mark.Size / 100.0)
        $hit = $false
        if ($mark.Kind -in 'Simple','Vibrant') {
            $bounds = Get-MarkTextBounds $mark $rect
            # Text is stored as an annotation. Hit-test its first line near the anchor.
            $bounds.Width = [Math]::Min($bounds.Width, $thickness * $mark.Text.Length)
            $bounds.Height = [Math]::Min($bounds.Height,$thickness * 1.5)
            $hit = $bounds.Contains($pointer)
        } else {
            $path = New-MarkPath $mark $rect
            $tip = [Drawing.Pen]::new([Drawing.Color]::Black,[single]($thickness + 14))
            try {
                if ($path.PointCount) {
                    $hit = $path.IsOutlineVisible($pointer,$tip)
                    if ($mark.Kind -in 'Solid box','Highlight box') { $hit = $hit -or $path.IsVisible($pointer) }
                } else {
                    $anchor = Get-MarkPoint $mark.Points[0] $rect
                    $hit = [Math]::Abs($anchor.X-$point.X) -lt $tip.Width / 2 -and
                           [Math]::Abs($anchor.Y-$point.Y) -lt $tip.Width / 2
                }
            } finally { $tip.Dispose(); $path.Dispose() }
        }
        if ($hit) {
            $markState.Undo.Push(@{ Index = $i; Mark = $mark; Removed = $true })
            $markState.Items.RemoveAt($i)
            $undoMark.Enabled = $true
            $picture.Invalidate()
            return
        }
    }
}
function New-PhotoMark([string]$kind,[Drawing.PointF]$point) {
    $highlight = $kind -in 'Highlighter','Highlight box'
    $color = if ($markColor.SelectedItem -ne 'Tool default') {
        [Drawing.Color]::FromName([string]$markColor.SelectedItem)
    } elseif ($highlight) { [Drawing.Color]::Gold }
    elseif ($kind -eq 'Vibrant') { [Drawing.Color]::OrangeRed }
    elseif ($kind -eq 'Pen') { [Drawing.Color]::DodgerBlue }
    else { [Drawing.Color]::Black }
    if ($highlight) { $color = [Drawing.Color]::FromArgb(100,$color) }
    $size = if ($kind -in 'Simple','Vibrant') { $textSize.Value }
    elseif ($kind -eq 'Highlighter') { [Math]::Max(3,$strokeSize.Value * 2) }
    else { $strokeSize.Value }
    $points = [Collections.Generic.List[Drawing.PointF]]::new()
    $points.Add($point)
    @{ Kind = $kind; Points = $points; Size = $size; Color = $color; Text = $captionBox.Text.Trim() }
}
function Add-PhotoMark($mark) {
    $markState.Undo.Push(@{ Index = $markState.Items.Count; Removed = $false })
    $markState.Items.Add($mark)
    $undoMark.Enabled = $true
}
function Draw-EditedPhoto($graphics,$bounds,[double]$scale = 1,[switch]$PrintPage,[switch]$Preview) {
    $image = $images.Working
    if (!$image -or $bounds.Width -le 0 -or $bounds.Height -le 0) { return }
    $crop = Get-CurrentPhotoCrop $image
    $rect = Get-PhotoDestination $bounds $crop $scale
    # Print bounds are in hundredths of an inch. Use up to 300 pixels per inch.
    $density = if ($PrintPage) { 3 } else { 1 }
    $pixelWidth = [Math]::Min($crop.Width,$rect.Width * $density)
    $pixelHeight = [Math]::Min($crop.Height,$rect.Height * $density)
    if ($Preview) {
        $values = foreach ($name in $adjustments.Keys) { $adjustments[$name].Value }
        $key = @($images.Version,$crop,$straighten.Value,$pixelWidth,$pixelHeight) + @($values) -join '|'
        if ($images.PreviewKey -ne $key) {
            $replacement = Get-EditedBitmap $crop $pixelWidth $pixelHeight
            if ($images.Preview) { $images.Preview.Dispose() }
            $images.Preview = $replacement
            $images.PreviewKey = $key
        }
        $sample = $images.Preview
    } else {
        $sample = Get-EditedBitmap $crop $pixelWidth $pixelHeight
    }
    $attributes = [Drawing.Imaging.ImageAttributes]::new()
    try {
        $graphics.InterpolationMode = 'HighQualityBicubic'
        $attributes.SetWrapMode([Drawing.Drawing2D.WrapMode]::TileFlipXY)
        $attributes.SetColorMatrix((New-PhotoColorMatrix 0 0 0 0 $filter.SelectedItem))
        $graphics.DrawImage($sample,$rect,0,0,$sample.Width,$sample.Height,[Drawing.GraphicsUnit]::Pixel,$attributes)
    } finally { $attributes.Dispose(); if (!$Preview) { $sample.Dispose() } }
    Draw-PhotoMarks $graphics $rect -PrintPage:$PrintPage
}
$picture.add_Paint({
    param($sender,$eventArgs)
    Draw-EditedPhoto $eventArgs.Graphics $sender.ClientRectangle -Preview
})
$picture.add_MouseDown({
    param($sender,$eventArgs)
    if (!$categoryButtons['Mark Up'].Checked -or !$images.Working -or $eventArgs.Button -ne 'Left') { return }
    $rect = Get-PhotoDestination $sender.ClientRectangle (Get-CurrentPhotoCrop $images.Working)
    if (!$rect.Contains($eventArgs.Location)) { return }
    if ($markState.Tool -eq 'Eraser') { Remove-MarkAt $eventArgs.Location $rect; return }
    if ($markState.Tool -in 'Simple','Vibrant' -and !$captionBox.Text.Trim()) {
        $captionBox.Focus() | Out-Null
        return
    }
    $mark = New-PhotoMark $markState.Tool (Get-NormalizedMarkPoint $eventArgs.Location $rect)
    if ($mark.Kind -in 'Simple','Vibrant') { Add-PhotoMark $mark }
    else { $markState.Draft = $mark; $sender.Capture = $true }
    $sender.Invalidate()
})
function Update-MarkDraft($sender,[Drawing.Point]$location) {
    if (!$markState.Draft) { return }
    $rect = Get-PhotoDestination $sender.ClientRectangle (Get-CurrentPhotoCrop $images.Working)
    $point = Get-NormalizedMarkPoint $location $rect
    $points = $markState.Draft.Points
    if ($markState.Draft.Kind -in 'Pen','Highlighter' -or $points.Count -eq 1) {
        if ($points[$points.Count - 1] -ne $point) { $points.Add($point) }
    } else { $points[1] = $point }
    $sender.Invalidate()
}
$picture.add_MouseMove({ param($sender,$eventArgs) Update-MarkDraft $sender $eventArgs.Location })
$picture.add_MouseUp({
    param($sender,$eventArgs)
    if ($eventArgs.Button -ne 'Left' -or !$markState.Draft) { return }
    Update-MarkDraft $sender $eventArgs.Location
    if ($markState.Draft.Points.Count -gt 1 -or $markState.Draft.Kind -in 'Pen','Highlighter') {
        Add-PhotoMark $markState.Draft
    }
    $markState.Draft = $null
    $sender.Capture = $false
    $sender.Invalidate()
})
$picture.add_MouseCaptureChanged({
    param($sender,$eventArgs)
    if (!$sender.Capture -and $markState.Draft) { $markState.Draft = $null; $sender.Invalidate() }
})
$form.Controls.Add($bar)
$doc = [Drawing.Printing.PrintDocument]::new()
if ($PrinterName) { $doc.PrinterSettings.PrinterName = $PrinterName }
$doc.OriginAtMargins = $true
$doc.DefaultPageSettings.Margins = [Drawing.Printing.Margins]::new(50,50,50,50)
$renderPhotoPage = [Drawing.Printing.PrintPageEventHandler]{
    param($sender,$page)
    $area = [Drawing.Rectangle]::new(0,0,$page.MarginBounds.Width,$page.MarginBounds.Height)
    if ($area.Width -le 0 -or $area.Height -le 0) { throw 'Reduce the margins in Page setup.' }
    Draw-EditedPhoto $page.Graphics $area ($printScale.Value / 100.0) -PrintPage
}
$doc.add_PrintPage($renderPhotoPage)
function Initialize-PhotoMedia {
    if (!('PhotoMedia' -as [type])) {
        Add-Type -AssemblyName System.Printing,ReachFramework,System.Xml.Linq
        $references = @(
            [Drawing.Printing.PrintDocument].Assembly.Location
            [System.Printing.PrintQueue].Assembly.Location
            [System.Printing.PrintTicket].Assembly.Location
            [System.Xml.Linq.XElement].Assembly.Location
            'System.Core.dll'
            'System.Xml.dll'
        ) | Select-Object -Unique
        Add-Type -Path (Join-Path $PSScriptRoot 'PhotoMedia.cs') -ReferencedAssemblies $references
    }
}
function Update-PhotoMedia {
    $printer = $doc.PrinterSettings.PrinterName
    if ($printer -and $mediaState.Printer -eq $printer) { return }
    $mediaList.Items.Clear()
    [void]$mediaList.Items.Add('Printer default')
    $mediaList.SelectedIndex = 0
    if (!$doc.PrinterSettings.IsValid) {
        $mediaStatus.Text = 'Choose an installed printer in Page setup.'
        return
    }
    try {
        Initialize-PhotoMedia
        $options = [PhotoMedia]::List($printer)
        foreach ($option in $options) { [void]$mediaList.Items.Add($option) }
        $mediaState.Printer = $printer
        $mediaStatus.Text = if ($options.Length) { $printer } else { 'This driver only provides its default media setting.' }
    } catch {
        $mediaStatus.Text = 'Could not read paper types from the selected printer.'
        Write-Verbose $_.Exception.Message
    }
}
function New-PhotoPrintJob {
    Initialize-PhotoMedia
    $job = [Drawing.Printing.PrintDocument]::new()
    try {
        $job.PrinterSettings = $doc.PrinterSettings.Clone()
        $job.DefaultPageSettings = $doc.DefaultPageSettings.Clone()
        $job.DefaultPageSettings.PrinterSettings = $job.PrinterSettings
        $job.DocumentName = $doc.DocumentName
        $job.OriginAtMargins = $doc.OriginAtMargins
        $job.add_PrintPage($renderPhotoPage)
        [PhotoMedia]::Apply($job,[string]$mediaList.SelectedItem)
        $job
    } catch { $job.Dispose(); throw }
}
function Show-PrintDialog($dialog) {
    $job = $null
    try {
        if ($dialog -is [Windows.Forms.PrintPreviewDialog] -and $mediaList.SelectedIndex -gt 0) {
            $job = New-PhotoPrintJob
        }
        $dialog.Document = if ($job) { $job } else { $doc }
        if ($dialog.ShowDialog($form) -eq 'OK' -and $dialog -is [Windows.Forms.PrintDialog]) {
            if ($mediaList.SelectedIndex -gt 0) {
                $job = New-PhotoPrintJob
                $job.Print()
            } else { $doc.Print() }
        }
    } catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message,'Printer message') }
    finally {
        $dialog.Dispose()
        if ($job) { $job.Dispose() }
    }
}
$preview.Enabled = $print.Enabled = $saveCopy.Enabled = $savePdf.Enabled = $false
$setup.add_Click({ Show-PrintDialog ([Windows.Forms.PageSetupDialog]::new()) })
$preview.add_Click({ Show-PrintDialog ([Windows.Forms.PrintPreviewDialog]::new()) })
$print.add_Click({ Show-PrintDialog ([Windows.Forms.PrintDialog]::new()) })
$saveCopy.add_Click({
    $picker = [Windows.Forms.SaveFileDialog]::new()
    $picker.Filter = 'PNG image|*.png'
    $picker.DefaultExt = 'png'
    $picker.OverwritePrompt = $true
    $picker.FileName = [IO.Path]::GetFileNameWithoutExtension($doc.DocumentName) + '-edited.png'
    try {
        if ($picker.ShowDialog($form) -ne 'OK') { return }
        if ($picker.FileName -eq $images.SourcePath) { throw 'Choose a different filename to preserve the original photo.' }
        $source = $images.Working
        $crop = Get-CurrentPhotoCrop $source
        $bitmap = [Drawing.Bitmap]::new($crop.Width,$crop.Height)
        try {
            $surface = [Drawing.Graphics]::FromImage($bitmap)
            try { Draw-EditedPhoto $surface ([Drawing.Rectangle]::new(0,0,$crop.Width,$crop.Height)) }
            finally { $surface.Dispose() }
            $bitmap.Save($picker.FileName,[Drawing.Imaging.ImageFormat]::Png)
        } finally { $bitmap.Dispose() }
    } catch { [void][Windows.Forms.MessageBox]::Show($form,$_.Exception.Message,'Save a copy') }
    finally { $picker.Dispose() }
})
function Save-EditedPhotoPdf([string]$path,[Drawing.Size]$paper,[Drawing.Printing.Margins]$margins) {
    $available = [Drawing.Rectangle]::new(
        $margins.Left,$margins.Top,
        $paper.Width-$margins.Left-$margins.Right,$paper.Height-$margins.Top-$margins.Bottom)
    if ($available.Width -le 0 -or $available.Height -le 0) { throw 'Reduce the margins in Page setup.' }
    $crop = Get-CurrentPhotoCrop $images.Working
    $placement = Get-PhotoDestination $available $crop ($printScale.Value / 100.0)
    # Render up to 300 pixels per inch, with a size limit for large-format paper.
    $density = [Math]::Min(3,6000.0 / [Math]::Max($placement.Width,$placement.Height))
    $width = [Math]::Max(1,[int]($placement.Width * $density))
    $height = [Math]::Max(1,[int]($placement.Height * $density))
    $bitmap = [Drawing.Bitmap]::new($width,$height,[Drawing.Imaging.PixelFormat]::Format24bppRgb)
    try {
        $surface = [Drawing.Graphics]::FromImage($bitmap)
        try {
            $surface.Clear([Drawing.Color]::White)
            Draw-EditedPhoto $surface ([Drawing.Rectangle]::new(0,0,$width,$height))
        } finally { $surface.Dispose() }
        [PhotoPdf]::Save($path,$bitmap,$paper,$placement)
    } finally { $bitmap.Dispose() }
}
$savePdf.add_Click({
    $picker = [Windows.Forms.SaveFileDialog]::new()
    $picker.Filter = 'PDF document|*.pdf'
    $picker.DefaultExt = 'pdf'
    $picker.OverwritePrompt = $true
    $picker.FileName = [IO.Path]::GetFileNameWithoutExtension($doc.DocumentName) + '.pdf'
    try {
        if ($picker.ShowDialog($form) -ne 'OK') { return }
        $page = $doc.DefaultPageSettings
        $paper = if ($doc.PrinterSettings.IsValid) {
            $page.Bounds.Size
        } else {
            # Provide a usable PDF even on PCs with no installed printer.
            [Drawing.Size]::new(850,1100)
        }
        Save-EditedPhotoPdf $picker.FileName $paper $page.Margins
    } catch { [void][Windows.Forms.MessageBox]::Show($form,$_.Exception.Message,'Save as PDF') }
    finally { $picker.Dispose() }
})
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
        if ($images.Original) { $images.Original.Dispose() }
        $images.Original = $photo
        $images.SourcePath = $picker.FileName
        Reset-PhotoEdits
        foreach ($panel in $categories.Values) { $panel.Enabled = $true }
        $reset.Enabled = $true
        $doc.DocumentName = [IO.Path]::GetFileName($picker.FileName)
        $form.Text = "$($doc.DocumentName) - Open Photo Print"
        $preview.Enabled = $print.Enabled = $saveCopy.Enabled = $savePdf.Enabled = $true
    } catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message,'Cannot open photo') }
    finally { $picker.Dispose() }
})
try {
    if ($SelfTest) {
        if (($categories.Keys -join '|') -ne 'Effects|Crop|Mark Up|Media Type' -or !$categoryButtons['Effects'].Checked) {
            throw 'Photo toolbar categories are incorrect'
        }
        $categoryButtons['Crop'].Checked = $true
        if ($presetGrid.Parent -ne $categories['Crop'] -or $panelHost.Controls[0] -ne $categories['Crop']) {
            throw 'Crop category did not open its panel'
        }
        $categoryButtons['Mark Up'].Checked = $true
        if ($captionBox.Parent -ne $categories['Mark Up'] -or $panelHost.Controls[0] -ne $categories['Mark Up']) {
            throw 'Mark Up category did not open its panel'
        }
        $images.Original = [Drawing.Bitmap]::new(20,10)
        $sourceGraphics = [Drawing.Graphics]::FromImage($images.Original)
        try { $sourceGraphics.Clear([Drawing.Color]::Red) } finally { $sourceGraphics.Dispose() }
        Reset-PhotoEdits
        if ($presetGrid.Controls.Count -ne 27 -or !$presetButtons['Original'].Checked -or $presetButtons['LinkedIn cover'].Tag -ne 'LinkedIn cover') {
            throw 'Crop preset grid is incomplete'
        }
        $presetButtons['Freeform'].Checked = $true
        $cropWidth.Value = 50
        $cropHeight.Value = 60
        $custom = Get-CurrentPhotoCrop $images.Working
        if ($custom.X -ne 5 -or $custom.Y -ne 2 -or $custom.Width -ne 10 -or $custom.Height -ne 6) {
            throw 'Freeform crop sizing failed'
        }
        $presetButtons['Square'].Checked = $true
        $straighten.Value = 20
        $upright = Get-EditedBitmap (Get-CurrentPhotoCrop $images.Working) 30 30
        try {
            foreach ($point in @(@(0,0),@(29,0),@(0,29),@(29,29))) {
                if ($upright.GetPixel($point[0],$point[1]).A -lt 250) { throw 'Straightening left a blank corner' }
            }
        } finally { $upright.Dispose(); $straighten.Value = 0 }
        $filter.SelectedItem = 'Black and white'
        $adjustments['Exposure'].Tag.Value = -30
        if ($adjustments['Exposure'].Value -ne -30) { throw 'Exposure slider did not update the exact value' }
        $paper = [Drawing.Bitmap]::new(100,100)
        try {
            $surface = [Drawing.Graphics]::FromImage($paper)
            try {
                $surface.Clear([Drawing.Color]::White)
                Draw-EditedPhoto $surface ([Drawing.Rectangle]::new(0,0,100,100)) 0.5
            } finally { $surface.Dispose() }
            $center = $paper.GetPixel(50,50)
            if ($center.R -ne $center.G -or $center.R -ne $center.B -or $center.R -lt 30 -or $center.R -gt 45 -or
                $paper.GetPixel(10,10).R -ne 255) { throw 'Edited photo render failed' }
        } finally { $paper.Dispose() }
        $categoryButtons['Media Type'].Checked = $true
        if ($mediaList.Parent -ne $categories['Media Type'] -or $mediaList.SelectedItem -ne 'Printer default') {
            throw 'Media Type panel did not load'
        }
        Initialize-PhotoMedia
        $canvasRect =  [Drawing.Rectangle]::new(0,0,120,120)
        $captionBox.Text = 'Test'
        $textSize.Value = 15
        $markColor.SelectedItem = 'White'
        Add-PhotoMark (New-PhotoMark 'Simple' ([Drawing.PointF]::new(.30,.35)))
        $markColor.SelectedItem = 'Tool default'
        $marker = New-PhotoMark 'Highlighter' ([Drawing.PointF]::new(.12,.18))
        $marker.Points.Add([Drawing.PointF]::new(.36,.18))
        Add-PhotoMark $marker
        $shape = New-PhotoMark 'Solid box' ([Drawing.PointF]::new(.65,.65))
        $shape.Points.Add([Drawing.PointF]::new(.85,.85))
        Add-PhotoMark $shape

        $sample = [Drawing.Bitmap]::new(120,120)
        try {
            $surface = [Drawing.Graphics]::FromImage($sample)
            try { Draw-EditedPhoto $surface $canvasRect }
            finally { $surface.Dispose() }
            $hasText = $false
            for ($x = 35; $x -lt 85 -and !$hasText; $x++) {
                for ($y = 42; $y -lt 72; $y++) {
                    if ($sample.GetPixel($x,$y).R -gt 220) { $hasText = $true; break }
                }
            }
            $highlight = $sample.GetPixel(27,22)
            if (!$hasText -or $highlight.R -lt 60 -or $highlight.R -gt 220 -or $sample.GetPixel(90,90).R -ne 0) {
                throw 'Text, translucent strokes, or shape rendering failed'
            }
            Remove-MarkAt ([Drawing.Point]::new(90,90)) $canvasRect
            if ($markState.Items.Count -ne 2) { throw 'Eraser did not remove the shape' }
            Undo-PhotoMark
            if ($markState.Items.Count -ne 3) { throw 'Undo did not restore the erased shape' }
            Undo-PhotoMark
            if ($markState.Items.Count -ne 2) { throw 'Undo did not remove the last added shape' }
        } finally { $sample.Dispose() }
        Reset-PhotoEdits
        if ($adjustments['VignetteMidpoint'].Value -ne 50) { throw 'Vignette reset failed' }
        $images.Working.Dispose()
        $images.Working = [Drawing.Bitmap]::new(40,40)
        $chart = [Drawing.Graphics]::FromImage($images.Working)
        try {
            $chart.Clear([Drawing.Color]::FromArgb(95,110,136))
            $chart.FillRectangle([Drawing.Brushes]::LightGray,20,0,20,40)
        } finally { $chart.Dispose() }
        $frame = [Drawing.Rectangle]::new(0,0,40,40)
        $checks = @{
            Dehaze = 100; Fade = 100; Sharpen = 100; LuminanceNoise = 100; ColorNoise = 100
            HighlightSaturation = 100; ShadowSaturation = 100; RadialBlur = 100; FullBlur = 100
            VignetteAmount = -100
        }
        foreach ($key in $checks.Keys) {
            $adjustments[$key].Value = $checks[$key]
            $edited = Get-EditedBitmap $frame 40 40
            try {
                $changed = $false
                foreach ($point in @(@(0,0),@(19,2),@(20,2),@(30,30))) {
                    if ($edited.GetPixel($point[0],$point[1]) -ne $images.Working.GetPixel($point[0],$point[1])) {
                        $changed = $true
                        break
                    }
                }
                if (!$changed) { throw "Effect did not change the test photo: $key" }
            } finally {
                $edited.Dispose()
                $adjustments[$key].Value = 0
            }
        }
        $samplePath = Join-Path ([IO.Path]::GetTempPath()) ('OpenPhotoPrint-test-' + [guid]::NewGuid().ToString('N') + '.pdf')
        try {
            Save-EditedPhotoPdf $samplePath ([Drawing.Size]::new(600,400)) ([Drawing.Printing.Margins]::new(50,50,50,50))
            $content = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($samplePath))
            if (!$content.StartsWith('%PDF-1.4') -or !$content.Contains('/MediaBox [0 0 432 288]') -or
                !$content.TrimEnd().EndsWith('%%EOF')) { throw 'PDF export did not produce the requested page.' }
        } finally { if ([IO.File]::Exists($samplePath)) { [IO.File]::Delete($samplePath) } }
        Write-Output 'Photo toolbar, editing, markup, and PDF export checks passed.'
    } else {
        [void]$form.ShowDialog()
    }
}
finally {
    if ($images.Preview) { $images.Preview.Dispose() }
    if ($images.Working) { $images.Working.Dispose() }
    if ($images.Original) { $images.Original.Dispose() }
    $doc.Dispose()
    foreach ($tile in $presetButtons.Values) { $tile.Image.Dispose() }
    $transformTips.Dispose()
    $form.Dispose()
}
