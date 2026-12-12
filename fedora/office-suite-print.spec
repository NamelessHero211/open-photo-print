Name:           office-suite-print
Version:        1.0.0
Release:        1%{?dist}
Summary:        Desktop printing, photo editing, and scanning
License:        MIT
URL:            https://github.com/NamelessHero211/open-photo-print
Source0:        %{name}-%{version}.tar.gz
BuildArch:      noarch
BuildRequires:  desktop-file-utils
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
install -d %{buildroot}%{_datadir}/icons/hicolor/192x192/apps
%{__python3} -c 'from PIL import Image, ImageOps; ImageOps.pad(Image.open("printer.png").convert("RGBA"), (192, 192), color=(0, 0, 0, 0)).save("%{buildroot}%{_datadir}/icons/hicolor/192x192/apps/%{name}.png")'
install -d %{buildroot}%{_bindir}
cat > %{buildroot}%{_bindir}/%{name} <<'LAUNCHER'
#!/bin/sh
exec /usr/bin/python3 -B /usr/share/office-suite-print/fedora/office_suite_print.py "$@"
LAUNCHER
chmod 0755 %{buildroot}%{_bindir}/%{name}
desktop-file-install --dir=%{buildroot}%{_datadir}/applications fedora/%{name}.desktop

%check
%{__python3} -B fedora/office_suite_print.py --self-test
desktop-file-validate %{buildroot}%{_datadir}/applications/%{name}.desktop

%files
%license LICENSE
%doc fedora/README.md
%{_bindir}/%{name}
%{_datadir}/%{name}/
%{_datadir}/applications/%{name}.desktop
%{_datadir}/icons/hicolor/192x192/apps/%{name}.png

%changelog
* Sat Dec 12 2026 Office Suite Print contributors <contributors@localhost> - 1.0.0-1
- Initial Fedora RPM.
