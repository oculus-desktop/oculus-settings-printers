
Name:           oculus-settings-printers
Version:        27.0
Release:        %autorelease -b 7
Summary:        Printer settings page
License:        GPL-3.0-or-later AND LGPL-3.0-or-later
URL:            https://github.com/oculus-desktop/oculus-settings-printers
# This spec lives in the source repository; the archive is "git archive" of the released commit
Source0:        %{name}-%{version}.tar.gz

BuildRequires:  meson
BuildRequires:  gcc
BuildRequires:  vala
BuildRequires:  gettext
BuildRequires:  desktop-file-utils
BuildRequires:  libappstream-glib
BuildRequires:  sassc
BuildRequires:  git
BuildRequires:  pkgconfig(gio-2.0)
BuildRequires:  pkgconfig(glib-2.0)
BuildRequires:  pkgconfig(gobject-2.0)
BuildRequires:  pkgconfig(granite-9)
BuildRequires:  pkgconfig(marble-9)
BuildRequires:  pkgconfig(marble-core-1)
BuildRequires:  pkgconfig(gtk4)
BuildRequires:  pkgconfig(libadwaita-1)
BuildRequires:  pkgconfig(orbylissettings)
BuildRequires:  cups-devel
Requires:       cups
Requires:       cups-pk-helper

BuildRequires:  dbus-daemon
BuildRequires:  xorg-x11-server-Xvfb

%description
The page of System Settings for adding printers and managing what they print.

It originated at elementary OS
(https://github.com/elementary/settings-printers) and is now maintained by
Oculus Desktop.

%prep
%autosetup

%build
%meson 
%meson_build

%install
%meson_install
%find_lang com.oculusdesktop.settings.printers

%check
# as the repositories' CI runs them: a virtual X display, no accessibility bus, software rendering
export LANG=C.UTF-8 NO_AT_BRIDGE=1 GTK_A11Y=none GSK_RENDERER=cairo GSETTINGS_BACKEND=memory GDK_BACKEND=x11
export XDG_RUNTIME_DIR="$(mktemp -d)"
xvfb-run -a -s '-screen 0 1280x800x24' dbus-run-session -- meson test -C %{_vpath_builddir} --print-errorlogs --timeout-multiplier 3

%files -f com.oculusdesktop.settings.printers.lang
%license COPYING
%{_libdir}/orbylissettings/
%{_metainfodir}/com.oculusdesktop.settings.printers.metainfo.xml

%changelog
%autochangelog
