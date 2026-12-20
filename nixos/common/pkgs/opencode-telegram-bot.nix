{
  lib,
  fetchFromGitHub,
  buildNpmPackage,
  nodejs_24,
  nix-update-script,
}:

buildNpmPackage (finalAttrs: {
  pname = "opencode-telegram-bot";
  version = "0.26.3";

  src = fetchFromGitHub {
    owner = "grinev";
    repo = "opencode-telegram-bot";
    tag = "v${finalAttrs.version}";
    hash = "sha256-kgD1TXOqDPalocW7HNiZz31bbUMiyJ6xu0cPYBVzjhs=";
  };

  nodejs = nodejs_24;

  npmDepsHash = "sha256-1PeS2g4rU/E2+ITWYO3troB1v3FlnHFWrIWlZWImjHg=";

  # Avoid notifying about requests immediately auto-approved by a TUI client.
  patches = [
    ./opencode-telegram-bot/auto-permission-notices.patch
    # The e2e launcher test resolved on 'exit', which can race the piped output
    # and fail with an empty message under load; upstream v0.26.6 still does.
    ./opencode-telegram-bot/e2e-wait-for-close.patch
  ];

  postPatch = ''
    mkdir -p tests/bot/events
    cp ${./opencode-telegram-bot/background-notice-delivery.test.ts} tests/bot/events/background-notice-delivery.test.ts
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    npm run typecheck
    npm run lint
    # Vitest defaults to one worker per core and a 10s hook timeout. Cold
    # workers importing the module graph during beforeEach can exceed that
    # while other derivations build in parallel with `sup`.
    npm test -- --maxWorkers=4 --hookTimeout=60000
    runHook postCheck
  '';

  passthru.updateScript = nix-update-script { };

  meta = {
    description = "Telegram client for OpenCode: run and monitor coding tasks from chat";
    homepage = "https://github.com/grinev/opencode-telegram-bot";
    license = lib.licenses.mit;
    mainProgram = "opencode-telegram";
    platforms = lib.platforms.unix;
  };
})
