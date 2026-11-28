{
  lib,
  mkHyprlandPlugin,
  pkg-config,
  pixman,
  libdrm,
  pango,
  libinput,
  udev,
  wayland,
  libxkbcommon,
}:

mkHyprlandPlugin {
  pluginName = "hypr-smooth-scroll";
  version = "0.1.0";
  src = ./hypr-smooth-scroll;

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ pixman libdrm pango libinput udev wayland libxkbcommon ];

  buildPhase = ''
    runHook preBuild
    c++ -shared -fPIC --no-gnu-unique -O2 -std=c++2b smooth-scroll.cpp \
      -o hypr-smooth-scroll.so \
      $(pkg-config --cflags pixman-1 libdrm hyprland pangocairo libinput libudev wayland-server xkbcommon)
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 hypr-smooth-scroll.so $out/lib/libhypr-smooth-scroll.so
    runHook postInstall
  '';

  meta = {
    description = "Mos-style smooth wheel scrolling for Hyprland";
    homepage = "https://github.com/diogocezar/omarchy-hymos";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
