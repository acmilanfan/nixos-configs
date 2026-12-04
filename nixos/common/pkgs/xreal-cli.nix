{ lib, rustPlatform }:

rustPlatform.buildRustPackage {
  pname = "xreal-cli";
  version = "0.1.0";

  src = ./xreal-cli;
  cargoLock.lockFile = ./xreal-cli/Cargo.lock;

  meta = with lib; {
    description = "Unofficial CLI for XREAL One-series glasses";
    license = licenses.mit;
    mainProgram = "xreal";
    platforms = platforms.unix;
  };
}
