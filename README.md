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

- **Print Document** opens PDF, XPS, Word, OpenDocument, RTF, or text files in the associated Windows reader. Use Ctrl+P there and select the printer.
- **Print Photo** opens the photo workspace with the dashboard printer selected. Open a JPEG, PNG, or BMP, choose page settings, preview, then print.
- **Scan** acquires an image through Windows Image Acquisition (WIA) and prompts for a save location.
- **Enhanced Scan** requests the scanner driver's common interface for scanning options. Available controls depend on the scanner and installed driver.
- **Cloud** lets you open Proton Drive, Google Drive, OneDrive, Dropbox, Box, or iCloud Drive. To print and scan local cloud files, sign in to the provider's Windows sync app, then choose **Link synced folder**. Select the actual synced folder for that provider. Photo and document pickers start there, and Scan to folder uses it as the initial save location. Keep the provider's sync client running to transfer changes. Folder links are saved per Windows user.

## Ink and toner

For standard TCP/IP printer ports configured with SNMP, the dashboard requests cartridge descriptions and remaining capacities from the Printer MIB and shows percentages when available. Other connections, including USB, can show Windows driver low or empty alerts. Missing measurements appear as **Levels unavailable**. Offline queues skip the network supply query.

## Development

Run the Windows checks from the repository folder:

    powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File .\OpenPhotoPrint.ps1 -SelfTest

Checks cover photo layout, dashboard and cloud view loading, connection status, and supply percentage handling. Printer hardware, scanner drivers, document readers, and cloud clients require integration testing on a configured Windows PC.

## License

MIT. See LICENSE. This project is independent of Canon and the cloud providers.

