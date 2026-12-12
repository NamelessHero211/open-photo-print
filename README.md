# Open Photo Print

An independent Windows desktop app for printing one photo per page. It uses the printer drivers installed in Windows, including compatible Canon drivers. It has no affiliation with Canon.

## Run

Extract the project to a folder and double-click Start.cmd on Windows 10 or 11 with Windows PowerShell 5.1. If Windows marks the downloaded ZIP as blocked, review the source, then use Properties > Unblock on the ZIP before extracting.

1. Open a JPEG, PNG, or BMP image.
2. Choose Page setup to set paper size, orientation, margins, and printer.
3. Open Print preview to inspect the centered photo at its printed proportions.
4. Choose Print to select an installed printer and submit the job. To try it without paper, select Microsoft Print to PDF if installed.

The photo scales proportionally to fit within the margins. Choose margins supported by your printer. The first version handles individual photos. Scanning, ink monitoring, and direct Wi-Fi printer setup are outside its scope.

## Develop

Edit OpenPhotoPrint.ps1 and run it with Windows PowerShell. Run the layout checks with:

    powershell.exe -NoProfile -File .\OpenPhotoPrint.ps1 -SelfTest

GitHub Actions runs the same checks on a Windows runner for pushes and pull requests.

## Publish to GitHub

Create an empty repository in your GitHub account. In this project folder, point Git at its URL and push:

    git remote add origin https://github.com/YOUR-ACCOUNT/open-photo-print.git
    git push -u origin main

If starting from the ZIP, initialize the extracted folder first with git init -b main, git add ., and git commit -m "Initial release".

## License

MIT. See LICENSE.
