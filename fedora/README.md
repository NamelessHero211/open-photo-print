# Office Suite Print on Fedora

## Install from Copr

Enable the [Office Suite Print Copr repository](https://copr.fedorainfracloud.org/coprs/namelesshero211/office-suite-print/) once, then install the package.

```sh
sudo dnf copr enable namelesshero211/office-suite-print
sudo dnf install office-suite-print
```

Fedora checks the Copr package signatures. New versions published to the repository are available through `sudo dnf upgrade` and Fedora Software.

## Run from source

Extract the ZIP, open a terminal in the extracted OfficeSuitePrint folder, and install the runtime packages:

```sh
sudo dnf install cups cups-client python3-tkinter python3-pillow python3-pillow-tk sane-backends sane-airscan
python3 fedora/office_suite_print.py
```

Set up the printer in Fedora's printer settings, then choose its CUPS queue in the app. For a network Canon TS7700, keep the printer and computer on the same network. Fedora's SANE AirScan backend can discover compatible network scanners. Check printer and scanner discovery with `lpstat -p` and `scanimage -L`. Some USB scanners need `sane-backends-drivers-scanners` or their manufacturer's Linux driver.

## Print queue and ink levels

Select a printer and click **View print queue** to see pending CUPS jobs. The list refreshes every five seconds. Ink levels refresh on the dashboard every 20 seconds. **From printer** means a direct IPP reading. **Reported by CUPS** means the scheduler provided the values, which may be cached.

If the dashboard shows **Ink levels unavailable**, use **Ink printer address** to enter the device IP address or IPP URL. This is useful with queues that hide the hardware address, including some DNS-SD queues. On the Canon TS7700, check the LAN settings for the printer's IP address. Devices that do not report remaining ink will continue to show the unavailable message.

## Features

- **Print Document** sends PDF, PostScript, and text to CUPS. Printer options such as paper size, media, tray, quality, color, and duplex appear when the queue reports them. For Word, OpenDocument, or RTF files, the app opens the associated desktop program. Print from that program.
- **Print Photo** supports centered crop presets, straighten, rotate, flip, brightness, contrast, saturation, sharpness, grayscale, and manual drawing, highlights, shapes, and text. Use print preview, save a PNG copy, or save a PDF.
- **Scan** lets you choose a SANE device and resolution. Scan one page at a time, preview each page, move it up or down, delete it, and save a single PDF in the displayed order. You can also save an individual page as PNG.
- **Cloud** opens provider websites or uses a folder you have already synced or mounted on the PC. The provider or sync client handles account sign-in and transfers.
- **Maintenance** opens the selected printer's CUPS page. If the local CUPS web interface is disabled, use Fedora's printer settings and your printer's controls for maintenance.

The Fedora app shows CUPS queue status. Canon's Windows-specific preferences and some advanced Windows photo adjustments are available in the Windows edition only.

Run the application checks with `python3 fedora/office_suite_print.py --self-test`.
## RPM and repository maintenance

The RPM installs the desktop launcher and its dependencies. It can also be launched with `office-suite-print`.

To generate the source RPM from a committed checkout on Fedora:

```sh
sudo dnf install git make rpm-build
make -f .copr/Makefile srpm spec=fedora/office-suite-print.spec outdir=dist
```

For a binary RPM, use the **Fedora RPM** workflow in GitHub Actions, or install the spec's build dependencies and run `rpmbuild --rebuild dist/*.src.rpm` on Fedora. Releases tagged `fedora-v*` trigger a build and attach both RPM files.

## Publish a Fedora update

1. Increase `Version` or `Release` in `fedora/office-suite-print.spec`.
2. Publish a stable GitHub Release from that commit with a new Fedora tag, such as `fedora-v1.1.0`. For a packaging-only update, include the RPM release number, such as `fedora-v1.1.0-2`.
3. Check **Publish Fedora release to Copr** in GitHub Actions for the Copr build link. Copr builds the tagged source and signs and publishes the successful RPMs. The separate **Fedora RPM** workflow attaches packages to the GitHub release.

The Copr workflow uses the `COPR_WEBHOOK_URL` Actions secret and requires auto-rebuild on the Office Suite Print SCM package in Copr. Running **Publish Fedora release to Copr** manually checks the connection without requesting a build.
