# Open Photo Print

An independent, MIT-licensed Windows desktop dashboard for printing and scanning. It runs with Windows PowerShell 5.1 on Windows 10 and 11.

## Windows executable

Double-click OpenPhotoPrint.exe to run the portable Windows application. The executable includes both views, the photo workspace and the printer image. It uses Windows PowerShell 5.1 and .NET Framework on the PC. No installer or administrator access is required.

To build the executable from source, run the following in Windows PowerShell:

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\Build.ps1

## Run from source

Extract the entire ZIP and double-click Start.cmd. Keep the scripts, XAML files, and printer image together. If Windows blocks the downloaded ZIP, review the source and use Properties > Unblock before extracting it.

Choose an installed printer in the header. Refresh status reloads Windows printer information. Online and offline reflect the Windows print queue's report. An unknown state is displayed when Windows cannot determine it. The header uses the same unbranded printer photo for every queue.

## Actions

- **Print Document** supports PDF, XPS, Word, OpenDocument, RTF, and text files through the associated Windows reader. After choosing a file, select your printer. **Printer preferences** opens the driver controls for that queue and can change its defaults for future jobs. Paper size, orientation, tray, media, quality, grayscale, scaling, duplex, booklet, binding, profiles, and stamps are available when the driver supports them. Select **Open document**, then use Ctrl+P in the reader and pick the same printer. For one job, use the reader's preview and the selected printer's Preferences or Properties in that print dialog.
- **Print Photo** opens the photo workspace with the dashboard printer selected. Open a JPEG, PNG, or BMP. Use the left toolbar to switch between **Effects**, **Crop**, and **Mark Up**. Effects groups sliders and exact values into Light, Color, Effects, Details, Split Tone, Blur, and Vignette. Alongside the light and color controls, it includes filters, clarity, grain, dehaze, fade, sharpening, luminance and color noise reduction, separate highlight and shadow toning, full and edge-weighted radial blur, and vignette amount and midpoint. Crop includes straightening, rotation, horizontal and vertical flip, and a three-column grid of photo ratios and social presets. Select Freeform for custom crop width and height, then adjust its position under the grid. Print scale sets the size on paper without changing the crop. Mark Up has Simple and Vibrant text, outlined and filled shapes, arrows, lines, a pen, a translucent highlighter, and an eraser that removes individual annotations. Type text and click the photo to place it, or drag to draw. Use Undo mark to undo additions and erasures. Marks are positioned relative to the visible crop and appear in saved copies and prints. **Media Type** lists paper and transfer options reported by the selected printer, including the Canon TS7700 media list when using its Canon driver. The chosen type is applied to the photo print job. Use **Printer default** to keep the driver setting. Use **Save a copy** to export an edited PNG, or **Save as PDF** to export a single page with the current paper size, orientation, margins, and print scale. PDF export works locally and uses Letter paper when Windows has no valid printer selected. Set the paper and margins in **Page setup** and use **Print scale** to size the photo within that area. **Print preview** shows the edits and scale before printing. The original file is preserved.
- **Scan** uses a WIA scanner when available. If Windows finds none, it can scan a color JPEG at 300 dpi from a compatible network flatbed using the address of the selected printer queue. Choose the Canon driver queue when it exposes the printer address. Choose JPEG or PDF in the Save scan dialog before a network scan starts. For WIA scans, choose the image format or PDF after scanning. For one page, choose **PDF document**. To combine pages, choose **PDF (multiple pages)**, replace the sheet on the flatbed after each scan, and click **Scan next page**. Select any page to preview it, move it up or down, or delete it. **Save PDF** exports the pages in the order shown.
- **Enhanced Scan** uses the WIA settings dialog or opens the installed Canon Scan Utility when Windows cannot find a WIA scanner. The Canon utility can also serve as a fallback when the network scanner cannot be detected. When using Canon Scan Utility from Cloud, set the linked folder as its save location.
- **Cloud** lets you open Proton Drive, Google Drive, OneDrive, Dropbox, Box, or iCloud Drive. To print and scan local cloud files, sign in to the provider's Windows sync app, then choose **Link synced folder**. Select the actual synced folder for that provider. Photo and document pickers start there, and Scan to folder uses it as the initial save location. Keep the provider's sync client running to transfer changes. Folder links are saved per Windows user.

- **Maintenance** sits to the right of Cloud. For a Canon printer it opens the installed IJ Printer Assistant Tool when Windows lists it. If the tool asks which device to service, choose the same printer as on the dashboard. Otherwise the tile opens the selected queue's printer preferences, where the manufacturer can provide a Maintenance or Utility tab.

## Ink and toner

For printer queues with a network address, the dashboard requests supply levels over IPP. When the printer returns no levels and the port has SNMP configured, it checks the Printer MIB. Choose the Canon driver queue if Windows also lists the printer on an IPP or WSD queue with no accessible address. Other connections, including USB, can show Windows driver low or empty alerts. Missing measurements appear as **Levels unavailable**. Offline queues skip the network supply query.

## Development

Run the Windows checks from the repository folder:

    powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File .\OpenPhotoPrint.ps1 -SelfTest

Checks cover photo layout, dashboard and cloud view loading, connection status, and supply percentage handling. Printer hardware, scanner drivers, document readers, and cloud clients require integration testing on a configured Windows PC.

## License

MIT. See LICENSE. This project is independent of Canon and the cloud providers.
