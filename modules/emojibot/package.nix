# Emojibot (github.com/taciturnaxolotl/emojibot), pinned to one commit and
# bundled into one file that bun runs. It installs nothing when it starts.
#
# To update: change `rev` and `version`, set both hashes to lib.fakeHash, and
# build `.#nixosConfigurations.warp.config.patchwork.services.emojibot.package`
# twice. Each build prints one correct hash. Read the commits between the two
# revisions first: the bot holds a Slack session.
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  bun,
  makeBinaryWrapper,
}:
let
  version = "2.0.6-unstable-2026-12-02";

  src = fetchFromGitHub {
    owner = "taciturnaxolotl";
    repo = "emojibot";
    rev = "69645d618653985f55f3d4eb8936cc70325c78c4";
    hash = "sha256-B0DLZIEirixwkv7zoTVXcpes+qB53FXYsxaTpjLHsPw=";
  };

  # Fixed output: the packages in bun.lock, which has a checksum for each. No
  # package runs an install script.
  nodeModules = stdenvNoCC.mkDerivation {
    pname = "emojibot-node-modules";
    inherit version src;
    nativeBuildInputs = [ bun ];
    dontConfigure = true;
    buildPhase = ''
      runHook preBuild
      export HOME=$TMPDIR
      bun install --frozen-lockfile --production --ignore-scripts --no-progress
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      rm -rf node_modules/.cache
      cp -R node_modules $out
      runHook postInstall
    '';
    # A store path in a fixed output is an error, and patchShebangs adds them.
    dontFixup = true;
    outputHashMode = "recursive";
    outputHash = "sha256-NGarz1F1bMIXgvkASqwwg17OrB9tmC1qZwg7P3wPipk=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "emojibot";
  inherit version src;
  patches = [
    ./only-slack-hosts.patch
    ./admins-delete.patch
  ];
  nativeBuildInputs = [
    bun
    makeBinaryWrapper
  ];
  dontConfigure = true;
  buildPhase = ''
    runHook preBuild
    export HOME=$TMPDIR
    cp -R ${nodeModules} node_modules
    bun build --target=bun src/index.ts --outfile emojibot.js
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm644 emojibot.js $out/share/emojibot/emojibot.js
    makeBinaryWrapper ${lib.getExe bun} $out/bin/emojibot \
      --add-flags "run $out/share/emojibot/emojibot.js"
    runHook postInstall
  '';
  passthru = { inherit nodeModules; };
  meta = {
    description = "Slack bot that adds custom emoji from a channel";
    homepage = "https://github.com/taciturnaxolotl/emojibot";
    license = lib.licenses.mit;
    mainProgram = "emojibot";
  };
}
