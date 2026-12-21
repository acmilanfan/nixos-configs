{
  lib,
  buildGoModule,
  src,
}:

buildGoModule {
  pname = "wd-org-bridge";
  version = "0.1.0";

  inherit src;
  vendorHash = "sha256-mGKxBRU5TPgdmiSx0DHEd0Ys8gsVD/YdBfbDdSVpC3U=";
  subPackages = [ "cmd/wd-org-bridge" ];

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    go test -timeout 120s ./...
    runHook postCheck
  '';

  meta = {
    description = "Two-way Org sync bridge for Weekenduo";
    mainProgram = "wd-org-bridge";
    platforms = lib.platforms.unix;
  };
}
