Name:       remotedesk
Version:    1.5.5
Release:    0
Summary:    RPM package
License:    GPL-3.0
URL:        https://hdmp.cn
Vendor:     HDMP <info@hdmp.cn>
Requires:   gtk3 libxcb libXfixes alsa-lib libva gstreamer1-plugins-base
Recommends: libayatana-appindicator-gtk3 libxdo libdrm.so.2()(64bit) libEGL.so.1()(64bit) libGLESv2.so.2()(64bit)
Provides:   libdesktop_drop_plugin.so()(64bit), libdesktop_multi_window_plugin.so()(64bit), libfile_selector_linux_plugin.so()(64bit), libflutter_custom_cursor_plugin.so()(64bit), libflutter_linux_gtk.so()(64bit), libscreen_retriever_plugin.so()(64bit), libtray_manager_plugin.so()(64bit), liburl_launcher_linux_plugin.so()(64bit), libwindow_manager_plugin.so()(64bit), libwindow_size_plugin.so()(64bit), libtexture_rgba_renderer_plugin.so()(64bit)
# libdrmtap is dlopen-ed by the root service only when DRM capture is on, and falls back if it cannot
# load, so its own dependencies (newer glibc, EGL, libdrm) must not become requirements of the package.
%global __requires_exclude_from ^/usr/lib/remotedesk/.*$
%global __provides_exclude_from ^/usr/lib/remotedesk/.*$

# https://docs.fedoraproject.org/en-US/packaging-guidelines/Scriptlets/

%description
The best open-source remote desktop client software, written in Rust.

%prep
# we have no source, so nothing here

%build
# we have no source, so nothing here

# %global __python %{__python3}

%install

mkdir -p "%{buildroot}/usr/share/remotedesk" && cp -r ${HBB}/flutter/build/linux/x64/release/bundle/* -t "%{buildroot}/usr/share/remotedesk"
mkdir -p "%{buildroot}/usr/bin"
install -Dm 644 $HBB/res/remotedesk.service -t "%{buildroot}/usr/share/remotedesk/files"
install -Dm 644 $HBB/res/remotedesk.desktop -t "%{buildroot}/usr/share/remotedesk/files"
install -Dm 644 $HBB/res/remotedesk-link.desktop -t "%{buildroot}/usr/share/remotedesk/files"
install -Dm 644 $HBB/res/128x128@2x.png "%{buildroot}/usr/share/icons/hicolor/256x256/apps/remotedesk.png"
install -Dm 644 $HBB/res/scalable.svg "%{buildroot}/usr/share/icons/hicolor/scalable/apps/remotedesk.svg"
mkdir -p "%{buildroot}/usr/lib/remotedesk"
so=$(find "${DRMTAP_PREBUILT_DIR:-${HBB}/third_party/libdrmtap/build-pkg}" -maxdepth 1 -type f -name 'libdrmtap.so.0.*' 2>/dev/null || true)
if [ -n "$so" ]; then install -Dm 755 "$so" -t "%{buildroot}/usr/lib/remotedesk"; ln -s "$(basename "$so")" "%{buildroot}/usr/lib/remotedesk/libdrmtap.so.0"; fi

%files
/usr/share/remotedesk/*
/usr/lib/remotedesk
/usr/share/remotedesk/files/remotedesk.service
/usr/share/icons/hicolor/256x256/apps/remotedesk.png
/usr/share/icons/hicolor/scalable/apps/remotedesk.svg
/usr/share/remotedesk/files/remotedesk.desktop
/usr/share/remotedesk/files/remotedesk-link.desktop

%changelog
# let's skip this for now

%pre
# can do something for centos7
case "$1" in
  1)
    # for install
  ;;
  2)
    # for upgrade
    systemctl stop remotedesk || true
  ;;
esac

%post
cp /usr/share/remotedesk/files/remotedesk.service /etc/systemd/system/remotedesk.service
cp /usr/share/remotedesk/files/remotedesk.desktop /usr/share/applications/
cp /usr/share/remotedesk/files/remotedesk-link.desktop /usr/share/applications/
ln -sf /usr/share/remotedesk/RemoteDesk /usr/bin/remotedesk
systemctl daemon-reload
systemctl enable remotedesk
systemctl start remotedesk
update-desktop-database

%preun
case "$1" in
  0)
    # for uninstall
    systemctl stop remotedesk || true
    systemctl disable remotedesk || true
    rm /etc/systemd/system/remotedesk.service || true
  ;;
  1)
    # for upgrade
  ;;
esac

%postun
case "$1" in
  0)
    # for uninstall
    rm /usr/bin/remotedesk || true
    rmdir /usr/lib/remotedesk || true
    rmdir /usr/local/remotedesk || true
    rmdir /usr/share/remotedesk || true
    rm /usr/share/applications/remotedesk.desktop || true
    rm /usr/share/applications/remotedesk-link.desktop || true
    update-desktop-database
  ;;
  1)
    # for upgrade
    rmdir /usr/lib/remotedesk || true
    rmdir /usr/local/remotedesk || true
  ;;
esac
