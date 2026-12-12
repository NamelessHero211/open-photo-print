param([string]$OutputPath = (Join-Path $PSScriptRoot 'OpenPhotoPrint.exe'))
$ErrorActionPreference = 'Stop'
$compiler = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
if (!(Test-Path -LiteralPath $compiler)) { throw 'The .NET Framework C# compiler is required.' }
$files = 'OpenPhotoPrint.ps1','Photo.ps1','PhotoTone.cs','PhotoPdf.cs','PhotoMedia.cs','Dashboard.xaml','Cloud.xaml','Document.xaml','printer.png','LICENSE'
$resources = foreach ($file in $files) { '/resource:{0},{1}' -f (Join-Path $PSScriptRoot $file),$file }
& $compiler /nologo /target:winexe /platform:anycpu /optimize+ /reference:System.Windows.Forms.dll "/out:$OutputPath" @resources (Join-Path $PSScriptRoot 'Program.cs')
if ($LASTEXITCODE) { throw 'Windows executable build failed.' }
