%define debug_package %{nil}
%global __os_install_post %{nil}
%global _binaries_in_noarch_packages_terminate_build 0

Name:       harbour-tech-web
Summary:    Adaptive Chromium Browser & Shared WebApp/PWA Engine for Sailfish OS
Version:    %{?_pkg_version:%{_pkg_version}}%{!?_pkg_version:0.2.8~alpha.3}
Release:    1
License:    GPL-3.0-or-later
URL:        https://github.com/ihusky02/Tech-Web
Source0:    %{name}-%{version}.tar.gz
ExclusiveArch: aarch64
AutoReqProv: no

Provides:   tech.web.com.pl
Requires:   sailfishsilica-qt5 >= 0.10.9
Requires:   libsailfishapp-launcher
Requires:   pyotherside-qml-plugin-python3-qt5 >= 1.5

%description
Tech-Web is a modern web browser and shared WebApp/PWA engine for Sailfish OS
powered by an unprivileged, sandboxed Chromium Ozone-Wayland runtime without
Android or Flatpak. Features native Sailfish OS Jolla Keyboard (Maliit), true
mobile viewport scaling, interactive bookmark folders, first-run search engine
picker, Parental Control with 6-digit guardian PIN and audit log, E2EE Google
Drive bookmark/password sync, opt-in verified Widevine L3 DRM, and unified
Sailfish OS Settings -> System -> TechApps integration.

Note: Requires opt-qt5-qtwayland and opt-qt5-qtdeclarative-tools from
SailfishOS:Chum for the Qt 5.15 Wayland compositor bridge.

%prep
%setup -q -n %{name}-%{version}

%build
# QML + Python 3 + JavaScript + Shell runtime (no native compilation required)

%install
rm -rf %{buildroot}
mkdir -p \
    %{buildroot}%{_datadir}/%{name}/qml \
    %{buildroot}%{_datadir}/%{name}/python \
    %{buildroot}%{_datadir}/%{name}/engine \
    %{buildroot}%{_datadir}/applications

cp -a qml/* %{buildroot}%{_datadir}/%{name}/qml/
cp -a python/* %{buildroot}%{_datadir}/%{name}/python/
cp -a engine/* %{buildroot}%{_datadir}/%{name}/engine/
chmod 0755 %{buildroot}%{_datadir}/%{name}/engine/*.sh
install -m 0644 VERSION %{buildroot}%{_datadir}/%{name}/VERSION
if [ -f uninstall.sh ]; then
    install -m 0755 uninstall.sh %{buildroot}%{_datadir}/%{name}/uninstall.sh
fi
if [ -d techapps-settings ]; then
    cp -a techapps-settings %{buildroot}%{_datadir}/%{name}/techapps-settings
    chmod 0755 %{buildroot}%{_datadir}/%{name}/techapps-settings/install-techapps-hub.sh
fi

install -m 0644 %{name}.desktop %{buildroot}%{_datadir}/applications/%{name}.desktop
if [ -f %{name}-view.desktop ]; then
    install -m 0644 %{name}-view.desktop %{buildroot}%{_datadir}/applications/%{name}-view.desktop
fi

for sz in 86 108 128 172; do
    if [ -f icons/%{name}-${sz}.png ]; then
        mkdir -p %{buildroot}%{_datadir}/icons/hicolor/${sz}x${sz}/apps
        install -m 0644 icons/%{name}-${sz}.png %{buildroot}%{_datadir}/icons/hicolor/${sz}x${sz}/apps/%{name}.png
    fi
done

%post
if [ -x /opt/qt5/bin/qmlscene ]; then
    ln -sf /opt/qt5/bin/qmlscene /usr/bin/%{name}-view
fi

if [ -f %{_datadir}/%{name}/techapps-settings/install-techapps-hub.sh ]; then
    sh %{_datadir}/%{name}/techapps-settings/install-techapps-hub.sh %{_datadir}/%{name}/techapps-settings >/dev/null 2>&1 || true
fi

for h in /home/defaultuser /home/nemo; do
    [ -d "$h/.local/share/%{name}/runtime" ] && rm -rf "$h/.local/share/%{name}/runtime" || true
done

update-desktop-database %{_datadir}/applications >/dev/null 2>&1 || true
gtk-update-icon-cache -f %{_datadir}/icons/hicolor >/dev/null 2>&1 || true

%postun
if [ "$1" -eq 0 ]; then
    rm -f /usr/bin/%{name}-view 2>/dev/null || true
    APPS_D="/usr/share/techapps-settings/apps.d"
    rm -f \
        "${APPS_D}/20-tech-web.json" \
        "${APPS_D}/TechWebSettingsPage.qml" \
        "${APPS_D}/TechWebAuditPage.qml" \
        "${APPS_D}/techweb_settings_helper.py" \
        "${APPS_D}/__pycache__/techweb_settings_helper"*.pyc 2>/dev/null || true
    if [ -d "${APPS_D}" ] && ! ls "${APPS_D}"/*.json >/dev/null 2>&1; then
        rm -rf /usr/share/techapps-settings /usr/share/jolla-settings/entries/techapps.json 2>/dev/null || true
    fi
fi
update-desktop-database %{_datadir}/applications >/dev/null 2>&1 || true
gtk-update-icon-cache -f %{_datadir}/icons/hicolor >/dev/null 2>&1 || true

%files
%defattr(-,root,root,-)
%{_datadir}/%{name}
%{_datadir}/applications/%{name}.desktop
%{_datadir}/applications/%{name}-view.desktop
%{_datadir}/icons/hicolor/*/apps/%{name}.png
