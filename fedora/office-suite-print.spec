%global appid io.github.namelesshero211.OfficeSuitePrint

Name:           office-suite-print
Version:        1.0.0
Release:        4%{?dist}
Summary:        Desktop printing, photo editing, and scanning
License:        MIT
URL:            https://github.com/NamelessHero211/open-photo-print
Source0:        %{name}-%{version}.tar.gz
BuildArch:      noarch
BuildRequires:  desktop-file-utils
BuildRequires:  appstream
BuildRequires:  python3-devel
BuildRequires:  python3-tkinter
BuildRequires:  python3-pillow
BuildRequires:  python3-pillow-tk
Requires:       cups-client
Requires:       sane-backends
Requires:       sane-airscan
Requires:       python3-tkinter
Requires:       python3-pillow
Requires:       python3-pillow-tk
Requires:       xdg-utils

%description
Office Suite Print prints through CUPS, scans through SANE, and combines
reordered scanned pages into a single PDF. It also provides a local photo
editor, print queue, and ink level reporting for compatible printers.

%prep
%autosetup

%build

%install
install -d %{buildroot}%{_datadir}/%{name}/fedora
install -pm 0644 fedora/*.py %{buildroot}%{_datadir}/%{name}/fedora/
install -pm 0644 printer.png %{buildroot}%{_datadir}/%{name}/
for size in 64 128; do
  install -d "%{buildroot}%{_datadir}/icons/hicolor/${size}x${size}/apps"
  %{__python3} -c 'import sys; from PIL import Image, ImageOps; size = int(sys.argv[1]); ImageOps.pad(Image.open("printer.png").convert("RGBA"), (size, size), color=(0, 0, 0, 0)).save(sys.argv[2])' "$size" "%{buildroot}%{_datadir}/icons/hicolor/${size}x${size}/apps/%{name}.png"
done
install -d %{buildroot}%{_bindir}
cat > %{buildroot}%{_bindir}/%{name} <<'LAUNCHER'
#!/bin/sh
exec /usr/bin/python3 -B /usr/share/office-suite-print/fedora/office_suite_print.py "$@"
LAUNCHER
chmod 0755 %{buildroot}%{_bindir}/%{name}
desktop-file-install --dir=%{buildroot}%{_datadir}/applications fedora/%{appid}.desktop
install -Dpm 0644 fedora/%{appid}.metainfo.xml %{buildroot}%{_metainfodir}/%{appid}.metainfo.xml

%check
%{__python3} -B fedora/office_suite_print.py --self-test
desktop-file-validate %{buildroot}%{_datadir}/applications/%{appid}.desktop
appstreamcli validate --no-net %{buildroot}%{_metainfodir}/%{appid}.metainfo.xml

%files
%license LICENSE
%doc fedora/README.md
%{_bindir}/%{name}
%{_datadir}/%{name}/
%{_datadir}/applications/%{appid}.desktop
%{_datadir}/icons/hicolor/64x64/apps/%{name}.png
%{_datadir}/icons/hicolor/128x128/apps/%{name}.png
%{_metainfodir}/%{appid}.metainfo.xml

%changelog
* Sat Dec 12 2026 Office Suite Print contributors <contributors@localhost> - 1.0.0-4
- Use Unix line endings for RPM builds on Fedora.

* Sat Dec 12 2026 Office Suite Print contributors <contributors@localhost> - 1.0.0-3
- Publish the Fedora package through the GitHub release and Copr workflow.

* Sat Dec 12 2026 Office Suite Print contributors <contributors@localhost> - 1.0.0-2
- Add AppStream metadata and standard launcher icon sizes.
* Sat Dec 12 2026 Office Suite Print contributors <contributors@localhost> - 1.0.0-1
- Initial Fedora RPM.
